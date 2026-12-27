//
//  MADPrivateStorage.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADPrivateStorage.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#if defined(_WIN32)
#include <aclapi.h>
#include <accctrl.h>
#include <io.h>
#include <sddl.h>
#include <stdio.h>
#include <wchar.h>
#include <windows.h>
#else
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <membership.h>
#include <sys/acl.h>
#include <sys/mount.h>
#else
#include <sys/vfs.h>
#endif
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif
#ifndef O_DIRECTORY
#define O_DIRECTORY 0
#endif
#endif

NSString * const MADPrivateStorageErrorDomain = @"com.everydayapps.mad.privatestorage";

#if defined(_WIN32)
static NSString * const MADPrivateStorageWin32ErrorDomain = @"com.everydayapps.mad.privatestorage.win32";
#endif

static NSError *MADPrivateError(MADPrivateStorageErrorCode code,
								NSString *message,
								NSString * _Nullable path,
								NSError * _Nullable underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"The MAD result cache could not be protected.";
	if (path.length > 0) userInfo[NSFilePathErrorKey] = path;
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADPrivateStorageErrorDomain code: code userInfo: userInfo];
}

#if defined(_WIN32)
static NSError *MADPrivateSystemError(NSString *message, NSString *path, int code) {
	NSError *underlying = code != 0 ? [NSError errorWithDomain: MADPrivateStorageWin32ErrorDomain
														  code: code
													  userInfo: @{ NSLocalizedDescriptionKey:
		[NSString stringWithFormat: @"Windows error %d.", code] }] : nil;
	return MADPrivateError(MADPrivateStorageErrorIO, message, path, underlying);
}
#else
static NSError *MADPrivateSystemError(NSString *message, NSString *path, int code) {
	NSError *underlying = nil;
	if (code != 0) {
		const char *text = strerror(code);
		NSString *description = text != NULL ? [NSString stringWithUTF8String: text] : nil;
		if (description == nil) description = @"unknown error";
		underlying = [NSError errorWithDomain: NSPOSIXErrorDomain
										 code: code
									 userInfo: @{ NSLocalizedDescriptionKey: description }];
	}
	return MADPrivateError(MADPrivateStorageErrorIO, message, path, underlying);
}
#endif

static BOOL MADPrivateValidateURL(NSURL * _Nullable url, NSString * _Nullable * _Nullable outPath,
								  NSError * _Nullable __autoreleasing * _Nullable error) {
	if (url == nil || !url.isFileURL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a local file location.", nil, nil);
		return NO;
	}
	NSString *raw = url.path;
	if (raw.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location has no path.", nil, nil);
		return NO;
	}
	NSString *path = [raw stringByStandardizingPath];
	NSString *last = path.lastPathComponent;
	if (path.length == 0 || last.length == 0 || [last isEqualToString: @"."] || [last isEqualToString: @".."]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed leaf path.", path.length > 0 ? path : nil, nil);
		return NO;
	}
	if (outPath != NULL) *outPath = path;
	return YES;
}

static NSString *MADPrivateComparablePath(NSString *path) {
	NSString *standard = path.stringByStandardizingPath;
#if defined(_WIN32)
	standard = [standard stringByReplacingOccurrencesOfString: @"/" withString: @"\\"];
	while (standard.length > 3 && [standard hasSuffix: @"\\"]) {
		standard = [standard substringToIndex: standard.length - 1];
	}
	return standard.lowercaseString;
#else
	return standard;
#endif
}

static void MADPrivateAddProtectedPath(NSMutableArray<NSString *> *paths, NSString * _Nullable path) {
	if (path.length == 0) return;
	NSString *standard = MADPrivateComparablePath(path);
	if (standard.length > 0) [paths addObject: standard];
}

/// Independently owned or system containers that must never be tightened as if
/// they were a MAD result namespace.  Only exact matches are refused; a leaf
/// inside one of them is a candidate namespace.
static BOOL MADPrivatePathIsProtectedContainer(NSString *path) {
	NSString *standard = MADPrivateComparablePath(path);
	if (standard.length == 0 || [standard isEqualToString: @"/"]) return YES;
#if defined(_WIN32)
	if (standard.length <= 3 &&
		([standard characterAtIndex: 1] == ':' || [standard characterAtIndex: 1] == '\\')) return YES;
	if ([standard hasPrefix: @"\\\\"]) return YES;
	if (standard.pathComponents.count <= 1) return YES;
#else
	if (standard.pathComponents.count <= 1) return YES;
#endif
	NSMutableArray<NSString *> *protected = [NSMutableArray array];
	MADPrivateAddProtectedPath(protected, NSHomeDirectory());
	MADPrivateAddProtectedPath(protected, NSTemporaryDirectory());
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, @"/tmp");
	MADPrivateAddProtectedPath(protected, @"/private/tmp");
	MADPrivateAddProtectedPath(protected, @"/var/tmp");
	MADPrivateAddProtectedPath(protected, @"/private/var/tmp");
	MADPrivateAddProtectedPath(protected, @"/Users");
	MADPrivateAddProtectedPath(protected, @"/Volumes");
	MADPrivateAddProtectedPath(protected, @"/System");
	MADPrivateAddProtectedPath(protected, @"/Library");
	MADPrivateAddProtectedPath(protected, @"/Applications");
#if defined(_WIN32)
	const char *envNames[] = { "USERPROFILE", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP",
		"SystemRoot", "ProgramData", "SystemDrive" };
	for (size_t i = 0; i < sizeof(envNames) / sizeof(envNames[0]); i++) {
		char *value = NULL;
		size_t valueLength = 0;
		if (_dupenv_s(&value, &valueLength, envNames[i]) == 0 && value != NULL) {
			if (*value != '\0') {
				MADPrivateAddProtectedPath(protected, [NSString stringWithUTF8String: value]);
			}
			free(value);
		}
	}
	MADPrivateAddProtectedPath(protected, [NSHomeDirectory() stringByAppendingPathComponent: @"Library"]);
#endif
	return [protected containsObject: standard];
}

static BOOL MADPrivateNameHasSuffix(NSString *name, NSArray<NSString *> *suffixes) {
	for (NSString *suffix in suffixes) {
		if ([name hasSuffix: suffix]) return YES;
	}
	return NO;
}

/// Names of MAD-managed result artifacts that may be tightened in place when
/// an existing namespace is repaired.  Anything else is unrelated and kept
/// untouched.
static BOOL MADPrivateIsManagedArtifactName(NSString *name) {
	if (name.length == 0) return NO;
	if ([name isEqualToString: @"generation.json"] ||
		[name isEqualToString: @"publication-format.json"] ||
		[name isEqualToString: @".publication-param.key"] ||
		[name isEqualToString: @".publication.lock"]) return YES;
	if ([name hasPrefix: @".mad-serve-pin-"] || [name hasPrefix: @".mad-stage-"] ||
		[name hasPrefix: @".mad-stable-"] || [name hasPrefix: @".mad-promote-"] ||
		[name hasPrefix: @".mad-private-"]) return YES;
	if (MADPrivateNameHasSuffix(name, @[ @".maddb", @".mdcache", @".madac",
			@".telemetry.json", @".maddb-journal", @".maddb-wal", @".maddb-shm" ])) return YES;
	return NO;
}

static BOOL MADPrivateIsManagedSubdirectoryName(NSString *name) {
	return [name isEqualToString: @"mac-designer"];
}

/// Existing directories that may be safely tightened must be recognizable
/// MAD-managed result namespaces (document/app-group hash handles, session or
/// operation scratch prefixes, the isolated designer cache, or the app-group
/// Cache leaf).  Creation may use a new name, but an unrecognized existing
/// directory is never modified.
static BOOL MADPrivateIsRecognizedManagedDirectoryName(NSString *name) {
	if (name.length == 0) return NO;
	if ([name isEqualToString: @"mac-designer"] || [name isEqualToString: @"Cache"]) return YES;
	// MAD session, preview, report, runner and diagnostic workspaces all use
	// the "mad-" prefix (older test/operation workspaces use longer names such
	// as mad-param-identity-* and mad-pin-test-*).
	if ([name hasPrefix: @"mad-"] && name.length > 4) return YES;
	BOOL allDigits = YES;
	for (NSUInteger i = 0; i < name.length; i++) {
		unichar c = [name characterAtIndex: i];
		if (c < '0' || c > '9') { allDigits = NO; break; }
	}
	if (allDigits) return YES;
	// Isolated test/operation scratch directories are often named by a UUID.
	if (name.length == 36) {
		for (NSUInteger i = 0; i < 36; i++) {
			unichar c = [name characterAtIndex: i];
			BOOL dash = (i == 8 || i == 13 || i == 18 || i == 23);
			if (dash) {
				if (c != '-') return NO;
			} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
				return NO;
			}
		}
		return YES;
	}
	return NO;
}

/// YES when `path` is at or below `root` after platform path normalization.
static BOOL MADPrivatePathIsAtOrBelow(NSString *path, NSString *root) {
	if (path.length == 0 || root.length == 0) return NO;
	NSString *p = MADPrivateComparablePath(path);
	NSString *r = MADPrivateComparablePath(root);
	if (p.length == 0 || r.length == 0) return NO;
	if ([p isEqualToString: r]) return YES;
#if defined(_WIN32)
	if (![r hasSuffix: @"\\"]) r = [r stringByAppendingString: @"\\"];
#else
	if (![r hasSuffix: @"/"]) r = [r stringByAppendingString: @"/"];
#endif
	return [p hasPrefix: r];
}

/// Require managed result directories to live below a supported MAD-managed
/// root (per-user cache, temporary directory, or Apple application-group
/// container).  Independent document/export/home/system directories are not
/// valid managed result namespaces.
static BOOL MADPrivatePathIsUnderSupportedManagedRoot(NSString *path) {
	NSMutableArray<NSString *> *roots = [NSMutableArray array];
	MADPrivateAddProtectedPath(roots, NSTemporaryDirectory());
	NSString *homeTemp = [NSHomeDirectory() stringByAppendingPathComponent: @"tmp"];
	MADPrivateAddProtectedPath(roots, homeTemp);
	MADPrivateAddProtectedPath(roots, [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject]);
	for (NSString *root in roots) {
		if (MADPrivatePathIsAtOrBelow(path, root)) return YES;
	}
#if defined(__APPLE__)
	NSString *lower = MADPrivateComparablePath(path).lowercaseString;
	if ([lower rangeOfString: @"/appgroup/"].location != NSNotFound ||
		[lower rangeOfString: @"/group containers/"].location != NSNotFound) {
		return YES;
	}
#endif
	return NO;
}

#pragma mark - POSIX

#if !defined(_WIN32)

#if defined(__APPLE__)
static BOOL MADAppleOwnerGUID(uuid_t outGUID) {
	memset(outGUID, 0, sizeof(uuid_t));
	return mbr_uid_to_uuid(geteuid(), outGUID) == 0;
}

/// Returns the number of entries in a macOS extended ACL.  macOS
/// acl_get_entry() returns 0 on success and -1 with errno EINVAL when no
/// further entry exists (the POSIX.1e Linux convention is 1/0).
static int MADAppleACLEntryCount(acl_t acl, BOOL *outError) {
	if (outError != NULL) *outError = NO;
	acl_entry_t entry = NULL;
	int count = 0;
	errno = 0;
	int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
	if (result == 0) {
		count = 1;
		for (;;) {
			errno = 0;
			result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
			if (result == 0) {
				count++;
				continue;
			}
			if (result == -1 && errno == EINVAL) break;
			if (outError != NULL) *outError = YES;
			break;
		}
	} else if (!(result == -1 && errno == EINVAL)) {
		if (outError != NULL) *outError = YES;
	}
	return count;
}

/// Iterates a macOS extended ACL.  Calls `visitor` for each entry and stops
/// when the visitor returns NO or on an error.  Returns NO if the ACL could
/// not be traversed completely.
static BOOL MADAppleACLIterate(acl_t acl, BOOL (^visitor)(acl_entry_t entry)) {
	acl_entry_t entry = NULL;
	errno = 0;
	int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
	if (result == -1 && errno == EINVAL) return YES;
	if (result != 0) return NO;
	for (;;) {
		if (!visitor(entry)) return YES;
		errno = 0;
		result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
		if (result == 0) continue;
		if (result == -1 && errno == EINVAL) return YES;
		return NO;
	}
}

/// Inspects an extended ACL on an open descriptor.  With `tighten` YES it
/// removes ALLOW entries for any principal other than the owner user, keeps
/// DENY entries and owner ALLOW entries, and verifies the result.  Unknown
/// entry tags/qualifiers are refused rather than guessed at.
static BOOL MADAppleACLCheck(int fd, NSString *path, BOOL tighten, BOOL *outPrivate, NSError **error) {
	if (outPrivate != NULL) *outPrivate = NO;
	errno = 0;
	acl_t current = acl_get_fd(fd);
	if (current == NULL) {
		int code = errno;
		if (code == ENOENT || code == ENOTSUP || code == EOPNOTSUPP) {
			if (outPrivate != NULL) *outPrivate = YES;
			return YES;
		}
		if (error) *error = MADPrivateSystemError(
			@"The result cache's access-control list could not be inspected.", path, code);
		return NO;
	}
	uuid_t ownerGUID;
	if (!MADAppleOwnerGUID(ownerGUID)) {
		acl_free(current);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current user identity is unavailable for the cache access check.", path, nil);
		return NO;
	}
	NSData *ownerGUIDData = [NSData dataWithBytes: ownerGUID length: sizeof(uuid_t)];
	BOOL countError = NO;
	int count = MADAppleACLEntryCount(current, &countError);
	if (countError) {
		acl_free(current);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The result cache's access-control list could not be read.", path, nil);
		return NO;
	}
	__block acl_t rebuilt = NULL;
	if (tighten) {
		rebuilt = acl_init(count + 1);
		if (rebuilt == NULL) {
			acl_free(current);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
				@"The result cache's reduced access-control list could not be allocated.", path, nil);
			return NO;
		}
	}
	__block BOOL foreignAllow = NO;
	__block BOOL unsupported = NO;
	BOOL traversed = MADAppleACLIterate(current, ^BOOL(acl_entry_t entry) {
		acl_tag_t tag = ACL_UNDEFINED_TAG;
		if (acl_get_tag_type(entry, &tag) != 0 ||
			(tag != ACL_EXTENDED_ALLOW && tag != ACL_EXTENDED_DENY)) {
			unsupported = YES;
			return NO;
		}
		void *qualifier = acl_get_qualifier(entry);
		if (qualifier == NULL) {
			unsupported = YES;
			return NO;
		}
		BOOL isOwner = tag == ACL_EXTENDED_ALLOW &&
			memcmp(qualifier, ownerGUIDData.bytes, sizeof(uuid_t)) == 0;
		acl_free(qualifier);
		BOOL keep = tag == ACL_EXTENDED_DENY || isOwner;
		if (!keep) foreignAllow = YES;
		if (tighten && keep) {
			acl_entry_t copy = NULL;
			if (acl_create_entry(&rebuilt, &copy) != 0 || acl_copy_entry(copy, entry) != 0) {
				unsupported = YES;
				return NO;
			}
		}
		return YES;
	});
	if (!traversed) unsupported = YES;
	BOOL ok = YES;
	if (unsupported) {
		ok = NO;
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The result cache has an access-control list that cannot be reduced to the current user.", path, nil);
	} else if (!tighten) {
		if (outPrivate != NULL) *outPrivate = !foreignAllow;
	} else {
		if (foreignAllow) {
			if (rebuilt == NULL || acl_set_fd(fd, rebuilt) != 0) {
				ok = NO;
				if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
					@"The result cache's access-control list could not be restricted to the current user.", path, nil);
			}
		}
		if (ok) {
			errno = 0;
			acl_t verify = acl_get_fd(fd);
			if (verify == NULL) {
				int code = errno;
				if (code != ENOENT && code != ENOTSUP && code != EOPNOTSUPP) {
					ok = NO;
					if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The result cache's restricted access-control list could not be verified.", path, nil);
				}
			} else {
				__block BOOL stillForeign = NO;
				BOOL verified = MADAppleACLIterate(verify, ^BOOL(acl_entry_t entry) {
					acl_tag_t tag = ACL_UNDEFINED_TAG;
					if (acl_get_tag_type(entry, &tag) != 0 ||
						(tag != ACL_EXTENDED_ALLOW && tag != ACL_EXTENDED_DENY)) {
						stillForeign = YES;
						return NO;
					}
					if (tag != ACL_EXTENDED_ALLOW) return YES;
					void *qualifier = acl_get_qualifier(entry);
					if (qualifier == NULL) {
						stillForeign = YES;
						return NO;
					}
					BOOL isOwner = memcmp(qualifier, ownerGUIDData.bytes, sizeof(uuid_t)) == 0;
					acl_free(qualifier);
					if (!isOwner) stillForeign = YES;
					return !stillForeign;
				});
				if (!verified) stillForeign = YES;
				acl_free(verify);
				if (stillForeign) {
					ok = NO;
					if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The result cache's access-control list still grants another principal access.", path, nil);
				}
			}
		}
		if (outPrivate != NULL) *outPrivate = ok;
	}
	acl_free(current);
	if (rebuilt != NULL) acl_free(rebuilt);
	return ok;
}
#endif

static BOOL MADPosixFilesystemIsSupported(int fd, NSString *path, NSError **error) {
	struct statfs fs;
	if (fstatfs(fd, &fs) != 0) {
		if (error) *error = MADPrivateSystemError(
			@"The storage filesystem of the result cache could not be inspected.", path, errno);
		return NO;
	}
#if defined(__APPLE__)
	if ((fs.f_flags & MNT_LOCAL) == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
		return NO;
	}
	char typeName[sizeof(fs.f_fstypename) + 1];
	memset(typeName, 0, sizeof(typeName));
	strncpy(typeName, fs.f_fstypename, sizeof(fs.f_fstypename));
	for (char *p = typeName; *p != '\0'; p++) {
		if (*p >= 'A' && *p <= 'Z') *p = (char)(*p - 'A' + 'a');
	}
	const char *networkTypes[] = { "nfs", "smbfs", "afpfs", "webdav", "cifs", "osxfuse",
		"macfuse", "fuse", "fusefs", "9p", "ncpfs", "cddafs", "acfs" };
	for (size_t i = 0; i < sizeof(networkTypes) / sizeof(networkTypes[0]); i++) {
		if (strcmp(typeName, networkTypes[i]) == 0) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
			return NO;
		}
	}
	return YES;
#else
	unsigned long type = (unsigned long)fs.f_type;
	switch (type) {
		case 0x6969UL:      // NFS
		case 0x517BUL:      // SMB
		case 0xFF534D42UL:  // CIFS
		case 0x5346414FUL:  // AFS
		case 0x73757245UL:  // CODA
		case 0x01021997UL:  // 9P
		case 0x65735546UL:  // FUSE (conservatively treated as ambiguous)
		case 0x786F4256UL:  // virtual shared folders
		case 0x00C36400UL:  // CEPH
		case 0x7461636FUL:  // OCFS2
		case 0x01161970UL:  // GFS2
		case 0x564CUL:      // NCP
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
			return NO;
		default:
			return YES;
	}
#endif
}

/// Checks owner, type, mode and ACL permissions.  `tighten` YES removes
/// group/other mode bits only (never adding owner permissions) and reduces an
/// Apple extended ACL to owner/deny entries.  `outWasPrivate` reports whether
/// the object was already private before any tightening.
static BOOL MADPosixCheckOrTightenFD(int fd,
									NSString *path,
									BOOL isDirectory,
									BOOL tighten,
									BOOL *outWasPrivate,
									NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache entry could not be inspected.", path, errno);
		return NO;
	}
	if (isDirectory ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"The MAD result cache path is not a directory; it was left unchanged."
						: @"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
		return NO;
	}
	if (st.st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	BOOL modePrivate = (st.st_mode & 0077) == 0;
#if defined(__APPLE__)
	BOOL aclPrivate = YES;
	if (!MADAppleACLCheck(fd, path, NO, &aclPrivate, error)) return NO;
#else
	BOOL aclPrivate = YES;
#endif
	BOOL wasPrivate = modePrivate && aclPrivate;
	if (outWasPrivate != NULL) *outWasPrivate = wasPrivate;
	if (!tighten || wasPrivate) return YES;
	if (isDirectory && !MADPrivateIsRecognizedManagedDirectoryName(path.lastPathComponent)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing directory is not a recognized MAD-managed result namespace; it was left unchanged.", path, nil);
		return NO;
	}
	if (!modePrivate) {
		mode_t target = (st.st_mode & 0777) & (isDirectory ? 0700 : 0600);
		if (fchmod(fd, target) != 0) {
			if (error) *error = MADPrivateSystemError(
				@"The MAD result cache permissions could not be restricted to the current user; existing files were preserved.",
				path, errno);
			return NO;
		}
	}
#if defined(__APPLE__)
	if (!aclPrivate) {
		BOOL nowPrivate = NO;
		if (!MADAppleACLCheck(fd, path, YES, &nowPrivate, error)) return NO;
		if (!nowPrivate) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The MAD result cache access-control list could not be restricted to the current user.", path, nil);
			return NO;
		}
	}
#endif
	struct stat after;
	if (fstat(fd, &after) != 0 || after.st_uid != geteuid() || (after.st_mode & 0077) != 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

static BOOL MADPosixValidateFilesystemAndMount(int fd, NSString *path, NSError **error) {
	if (!MADPosixFilesystemIsSupported(fd, path, error)) return NO;
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache location could not be inspected.", path, errno);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length > 0) {
		struct stat parentStat;
		if (stat(parent.fileSystemRepresentation, &parentStat) == 0 && parentStat.st_dev != st.st_dev) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The MAD result cache path is a mount point or another volume; it was refused rather than modified.", path, nil);
			return NO;
		}
	}
	return YES;
}

static BOOL MADPosixTightenEntryAt(int dirfd, NSString *name, NSString *directoryPath,
								   BOOL allowSubdirectory, NSError **error);
static BOOL MADPosixScanDirectoryEntries(int dirfd, NSString *directoryPath,
										 BOOL allowSubdirectory, NSError **error);

static BOOL MADPosixEnsureParentDirectory(NSString *path, NSError **error) {
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length == 0 || [parent isEqualToString: path]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path has no parent directory.", path, nil);
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDir = NO;
	if ([fileManager fileExistsAtPath: parent isDirectory: &isDir]) {
		if (!isDir) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"The parent of the MAD result cache path is not a directory.", parent, nil);
			return NO;
		}
		return YES;
	}
	NSError *createError = nil;
	if (![fileManager createDirectoryAtPath: parent withIntermediateDirectories: YES attributes: nil error: &createError]) {
		if (error) *error = createError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache parent directory could not be created.", parent, nil);
		return NO;
	}
	return YES;
}

static BOOL MADPosixOpenDirectoryNoFollow(NSString *path, int *outFD, NSError **error) {
	int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
	int fd = open(path.fileSystemRepresentation, flags);
	if (fd >= 0) {
		if (outFD != NULL) *outFD = fd;
		return YES;
	}
	int code = errno;
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache directory is a symbolic link; it was refused without following or modifying its target.", path, nil);
		} else if (!S_ISDIR(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
		} else {
			if (error) *error = MADPrivateSystemError(@"The result cache directory could not be opened.", path, code);
		}
	} else if (errno == ENOENT) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorNotDirectory,
			@"The MAD result cache directory does not exist.", path, nil);
	} else {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", path, errno);
	}
	return NO;
}

static BOOL MADPosixTightenEntryAt(int dirfd, NSString *name, NSString *directoryPath,
								   BOOL allowSubdirectory, NSError **error) {
	NSString *entryPath = [directoryPath stringByAppendingPathComponent: name];
	BOOL subdirName = MADPrivateIsManagedSubdirectoryName(name);
	struct stat lst;
	if (fstatat(dirfd, name.fileSystemRepresentation, &lst, AT_SYMLINK_NOFOLLOW) != 0) {
		if (errno == ENOENT) return YES;
		if (error) *error = MADPrivateSystemError(@"A MAD result cache entry could not be inspected.", entryPath, errno);
		return NO;
	}
	if (S_ISLNK(lst.st_mode)) {
		// Leave an unexpected link untouched; any active use as a managed
		// artifact is refused by the file validation before read or write.
		return YES;
	}
	if (subdirName) {
		if (!S_ISDIR(lst.st_mode)) return YES;
		if (!allowSubdirectory) return YES;
	} else if (!S_ISREG(lst.st_mode)) {
		// An unrelated non-regular entry that merely shares an artifact
		// filename shape is preserved untouched.
		return YES;
	}
	int flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC;
	if (subdirName) flags |= O_DIRECTORY;
	else flags |= O_NONBLOCK;
	int fd = openat(dirfd, name.fileSystemRepresentation, flags);
	if (fd < 0) {
		int code = errno;
		if (code == ENOENT) return YES;
		if (error) *error = MADPrivateSystemError(@"A MAD result cache entry could not be opened.", entryPath, code);
		return NO;
	}
	BOOL ok = YES;
	if (subdirName) {
		if (!MADPosixValidateFilesystemAndMount(fd, entryPath, error)) {
			ok = NO;
		} else {
			BOOL wasPrivate = NO;
			ok = MADPosixCheckOrTightenFD(fd, entryPath, YES, YES, &wasPrivate, error);
			if (ok && !wasPrivate) ok = MADPosixScanDirectoryEntries(fd, entryPath, NO, error);
		}
	} else {
		ok = MADPosixCheckOrTightenFD(fd, entryPath, NO, YES, NULL, error);
	}
	close(fd);
	return ok;
}

static BOOL MADPosixScanDirectoryEntries(int dirfd, NSString *directoryPath,
										 BOOL allowSubdirectory, NSError **error) {
	int dupfd = dup(dirfd);
	if (dupfd < 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", directoryPath, errno);
		return NO;
	}
	DIR *dir = fdopendir(dupfd);
	if (dir == NULL) {
		int code = errno;
		close(dupfd);
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", directoryPath, code);
		return NO;
	}
	BOOL ok = YES;
	rewinddir(dir);
	for (;;) {
		errno = 0;
		struct dirent *ent = readdir(dir);
		if (ent == NULL) {
			if (errno != 0 && ok) {
				if (error) *error = MADPrivateSystemError(@"The result cache directory could not be enumerated.", directoryPath, errno);
				ok = NO;
			}
			break;
		}
		NSString *name = [NSString stringWithUTF8String: ent->d_name];
		if (name.length == 0 || [name isEqualToString: @"."] || [name isEqualToString: @".."]) continue;
		if (!MADPrivateIsManagedArtifactName(name) && !MADPrivateIsManagedSubdirectoryName(name)) continue;
		if (!MADPosixTightenEntryAt(dirfd, name, directoryPath, allowSubdirectory, error)) {
			ok = NO;
			break;
		}
	}
	closedir(dir);
	return ok;
}

static BOOL MADPosixPrepareExistingDirectoryFD(int fd, NSString *path, BOOL scanChildren,
											   NSError **error) {
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", path, errno);
		return NO;
	}
	if (!S_ISDIR(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
		return NO;
	}
	if (!MADPosixValidateFilesystemAndMount(fd, path, error)) return NO;
	BOOL wasPrivate = NO;
	if (!MADPosixCheckOrTightenFD(fd, path, YES, YES, &wasPrivate, error)) return NO;
	if (!wasPrivate && scanChildren) {
		if (!MADPosixScanDirectoryEntries(fd, path, YES, error)) return NO;
	}
	return YES;
}

static BOOL MADPosixPrepareExistingDirectory(NSString *path, NSError **error) {
	int fd = -1;
	if (!MADPosixOpenDirectoryNoFollow(path, &fd, error)) return NO;
	BOOL ok = MADPosixPrepareExistingDirectoryFD(fd, path, YES, error);
	close(fd);
	return ok;
}

static BOOL MADPosixPrepareDirectory(NSString *path, BOOL create, NSError **error) {
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache directory is a symbolic link; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if (!S_ISDIR(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
			return NO;
		}
		return MADPosixPrepareExistingDirectory(path, error);
	}
	if (errno != ENOENT) {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", path, errno);
		return NO;
	}
	if (!create) return YES;
	if (!MADPosixEnsureParentDirectory(path, error)) return NO;
	if (mkdir(path.fileSystemRepresentation, 0700) != 0) {
		int code = errno;
		if (code == EEXIST) return MADPosixPrepareDirectory(path, NO, error);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be created privately.", path, code);
		return NO;
	}
	int fd = -1;
	if (!MADPosixOpenDirectoryNoFollow(path, &fd, error)) {
		(void)rmdir(path.fileSystemRepresentation);
		return NO;
	}
	BOOL ok = MADPosixPrepareExistingDirectoryFD(fd, path, NO, error);
	close(fd);
	if (!ok) (void)rmdir(path.fileSystemRepresentation);
	return ok;
}

static BOOL MADPosixOpenExistingRegular(NSString *path, int *outFD, NSError **error) {
	int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0 && (errno == EACCES || errno == EPERM)) {
		fd = open(path.fileSystemRepresentation, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	}
	if (fd >= 0) {
		if (outFD != NULL) *outFD = fd;
		return YES;
	}
	int code = errno;
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file is a symbolic link; it was refused without following or modifying its target.", path, nil);
		} else if (!S_ISREG(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
		} else {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be opened.", path, code);
		}
	} else if (errno == ENOENT) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO, @"The MAD result cache file does not exist.", path, nil);
	} else {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, errno);
	}
	return NO;
}

static BOOL MADPosixPrepareFile(NSString *path, BOOL create, NSError **error) {
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file is a symbolic link; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if (!S_ISREG(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
			return NO;
		}
		int fd = -1;
		if (!MADPosixOpenExistingRegular(path, &fd, error)) return NO;
		if (!MADPosixValidateFilesystemAndMount(fd, path, error)) {
			close(fd);
			return NO;
		}
		BOOL ok = MADPosixCheckOrTightenFD(fd, path, NO, YES, NULL, error);
		close(fd);
		return ok;
	}
	if (errno != ENOENT) {
		if (error) *error = MADPrivateSystemError(@"The result cache file could not be inspected.", path, errno);
		return NO;
	}
	if (!create) return YES;
	NSString *parent = path.stringByDeletingLastPathComponent;
	BOOL isDir = NO;
	if (parent.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &isDir] || !isDir) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorNotDirectory,
			@"The parent directory for a MAD result cache file does not exist.", path, nil);
		return NO;
	}
	int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
	if (fd < 0) {
		int code = errno;
		if (code == EEXIST) return MADPosixPrepareFile(path, NO, error);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be created privately.", path, code);
		return NO;
	}
	BOOL ok = MADPosixValidateFilesystemAndMount(fd, path, error);
	if (ok) ok = MADPosixCheckOrTightenFD(fd, path, NO, YES, NULL, error);
	close(fd);
	if (!ok) (void)unlink(path.fileSystemRepresentation);
	return ok;
}

static BOOL MADPosixValidateDestination(NSString *path, NSError **error) {
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *leaf = path.lastPathComponent;
	if (parent.length == 0 || leaf.length == 0 || [leaf isEqualToString: @"."] || [leaf isEqualToString: @".."]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is invalid.", path, nil);
		return NO;
	}
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file destination is a symbolic link; it was refused without following its target.", path, nil);
			return NO;
		}
		if (!S_ISREG(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", path, nil);
			return NO;
		}
		if (st.st_uid != geteuid()) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The MAD result cache file destination is owned by another user.", path, nil);
			return NO;
		}
	} else if (errno != ENOENT) {
		if (error) *error = MADPrivateSystemError(@"The result cache file destination could not be inspected.", path, errno);
		return NO;
	}
	return YES;
}

#if defined(__APPLE__) && TARGET_OS_IPHONE
static BOOL MADPrivateApplyAppleFileProtection(NSString *path, NSError **error) {
	NSError *attributeError = nil;
	if (![[NSFileManager defaultManager] setAttributes: @{ NSFileProtectionKey: NSFileProtectionCompleteUnlessOpen }
											ofItemAtPath: path error: &attributeError]) {
		if (error) *error = attributeError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file protection class could not be applied.", path, nil);
		return NO;
	}
	return YES;
}
#else
static BOOL MADPrivateApplyAppleFileProtection(NSString *path, NSError **error) {
	(void)path;
	(void)error;
	return YES;
}
#endif

static int MADPosixOpenParentDirectory(NSString *path, NSError **error) {
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path has no parent directory.", path, nil);
		return -1;
	}
	int dirfd = open(parent.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (dirfd < 0) {
		int code = errno;
		if (error) *error = MADPrivateSystemError(
			@"The parent directory of a MAD result cache file could not be opened.", parent, code);
	}
	return dirfd;
}

static BOOL MADPosixWriteDataPrivate(NSData *data, NSString *path, NSError **error) {
	if (!MADPosixValidateDestination(path, error)) return NO;
	int dirfd = MADPosixOpenParentDirectory(path, error);
	if (dirfd < 0) return NO;
	NSString *leaf = path.lastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	int fd = openat(dirfd, tempName.UTF8String, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
	if (fd < 0) {
		int code = errno;
		close(dirfd);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, code);
		return NO;
	}
	BOOL ok = MADPosixCheckOrTightenFD(fd, path, NO, YES, NULL, error);
	if (ok) {
		NSString *tempPath = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent: tempName];
		ok = MADPrivateApplyAppleFileProtection(tempPath, error);
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger total = data.length;
	NSUInteger written = 0;
	while (ok && written < total) {
		ssize_t chunk = write(fd, bytes + written, total - written);
		if (chunk < 0) {
			if (errno == EINTR) continue;
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be written.", path, code);
			ok = NO;
			break;
		}
		if (chunk == 0) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
				@"The MAD result cache file write made no progress.", path, nil);
			ok = NO;
			break;
		}
		written += (NSUInteger)chunk;
	}
	if (ok && close(fd) != 0) {
		int code = errno;
		fd = -1;
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be closed.", path, code);
		ok = NO;
	}
	if (fd >= 0) close(fd);
	if (ok) {
		if (renameat(dirfd, tempName.UTF8String, dirfd, leaf.UTF8String) != 0) {
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, code);
			ok = NO;
		}
	}
	if (!ok) (void)unlinkat(dirfd, tempName.UTF8String, 0);
	close(dirfd);
	return ok;
}

static BOOL MADPosixCopyFilePrivate(NSString *sourcePath, NSString *destinationPath, BOOL durable, NSError **error) {
	struct stat sourceStat;
	if (lstat(sourcePath.fileSystemRepresentation, &sourceStat) != 0) {
		if (error) *error = MADPrivateSystemError(@"The source result file could not be inspected.", sourcePath, errno);
		return NO;
	}
	if (S_ISLNK(sourceStat.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The source result file is a symbolic link; it was refused without following its target.", sourcePath, nil);
		return NO;
	}
	if (!S_ISREG(sourceStat.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The source result file is not a regular file.", sourcePath, nil);
		return NO;
	}
	int sourceFD = -1;
	if (!MADPosixOpenExistingRegular(sourcePath, &sourceFD, error)) return NO;
	struct stat openedSource;
	memset(&openedSource, 0, sizeof(openedSource));
	int sourceStatResult = fstat(sourceFD, &openedSource);
	if (sourceStatResult != 0 || !S_ISREG(openedSource.st_mode) ||
		openedSource.st_uid != geteuid()) {
		close(sourceFD);
		MADPrivateStorageErrorCode code = (sourceStatResult != 0 || !S_ISREG(openedSource.st_mode))
			? MADPrivateStorageErrorUnexpectedFileType : MADPrivateStorageErrorOwnershipMismatch;
		if (error) *error = MADPrivateError(code,
			@"The source result file is not a current-user-owned regular file.", sourcePath, nil);
		return NO;
	}
	if (!MADPosixValidateDestination(destinationPath, error)) {
		close(sourceFD);
		return NO;
	}
	int dirfd = MADPosixOpenParentDirectory(destinationPath, error);
	if (dirfd < 0) {
		close(sourceFD);
		return NO;
	}
	NSString *leaf = destinationPath.lastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	int fd = openat(dirfd, tempName.UTF8String, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
	if (fd < 0) {
		int code = errno;
		close(dirfd);
		close(sourceFD);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result copy.", destinationPath, code);
		return NO;
	}
	BOOL ok = MADPosixCheckOrTightenFD(fd, destinationPath, NO, YES, NULL, error);
	if (ok) {
		NSString *tempPath = [destinationPath.stringByDeletingLastPathComponent stringByAppendingPathComponent: tempName];
		ok = MADPrivateApplyAppleFileProtection(tempPath, error);
	}
	const size_t bufferSize = 256 * 1024;
	uint8_t *buffer = ok ? malloc(bufferSize) : NULL;
	if (ok && buffer == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"A copy buffer for the MAD result cache file could not be allocated.", destinationPath, nil);
		ok = NO;
	}
	while (ok) {
		ssize_t readCount = read(sourceFD, buffer, bufferSize);
		if (readCount < 0) {
			if (errno == EINTR) continue;
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"The source result file could not be read.", sourcePath, code);
			ok = NO;
			break;
		}
		if (readCount == 0) break;
		size_t offset = 0;
		while (offset < (size_t)readCount) {
			ssize_t chunk = write(fd, buffer + offset, (size_t)readCount - offset);
			if (chunk < 0) {
				if (errno == EINTR) continue;
				int code = errno;
				if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be written.", destinationPath, code);
				ok = NO;
				break;
			}
			if (chunk == 0) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
					@"The MAD result cache file copy made no progress.", destinationPath, nil);
				ok = NO;
				break;
			}
			offset += (size_t)chunk;
		}
	}
	free(buffer);
	close(sourceFD);
	if (ok && durable && fsync(fd) != 0) {
		int code = errno;
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", destinationPath, code);
		ok = NO;
	}
	if (ok && close(fd) != 0) {
		int code = errno;
		fd = -1;
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be closed.", destinationPath, code);
		ok = NO;
	}
	if (fd >= 0) close(fd);
	if (ok) {
		if (renameat(dirfd, tempName.UTF8String, dirfd, leaf.UTF8String) != 0) {
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", destinationPath, code);
			ok = NO;
		}
	}
	if (!ok) (void)unlinkat(dirfd, tempName.UTF8String, 0);
	close(dirfd);
	return ok;
}

static BOOL MADPosixDirectoryIsPrivate(NSString *path) {
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
	if (S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode)) return NO;
	int fd = -1;
	NSError *ignored = nil;
	if (!MADPosixOpenDirectoryNoFollow(path, &fd, &ignored)) return NO;
	if (!MADPosixValidateFilesystemAndMount(fd, path, &ignored)) {
		close(fd);
		return NO;
	}
	BOOL wasPrivate = NO;
	if (!MADPosixCheckOrTightenFD(fd, path, YES, NO, &wasPrivate, &ignored)) {
		close(fd);
		return NO;
	}
	close(fd);
	return wasPrivate;
}

static BOOL MADPosixFileIsPrivate(NSString *path) {
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
	if (S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode)) return NO;
	int fd = -1;
	NSError *ignored = nil;
	if (!MADPosixOpenExistingRegular(path, &fd, &ignored)) return NO;
	if (!MADPosixValidateFilesystemAndMount(fd, path, &ignored)) {
		close(fd);
		return NO;
	}
	BOOL wasPrivate = NO;
	if (!MADPosixCheckOrTightenFD(fd, path, NO, NO, &wasPrivate, &ignored)) {
		close(fd);
		return NO;
	}
	close(fd);
	return wasPrivate;
}

#pragma mark - Windows

#else

typedef struct {
	BYTE *buffer;
	PSID sid;
} MADWinSidBuffer;

static void MADWinSidBufferFree(MADWinSidBuffer *buffer) {
	if (buffer == NULL) return;
	free(buffer->buffer);
	buffer->buffer = NULL;
	buffer->sid = NULL;
}

static BOOL MADWinCopyTokenSid(TOKEN_INFORMATION_CLASS infoClass, MADWinSidBuffer *outSID) {
	memset(outSID, 0, sizeof(*outSID));
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, infoClass, NULL, 0, &needed);
	if (needed == 0) {
		CloseHandle(token);
		return NO;
	}
	BYTE *buffer = calloc(1, needed);
	if (buffer == NULL) {
		CloseHandle(token);
		return NO;
	}
	if (!GetTokenInformation(token, infoClass, buffer, needed, &needed)) {
		free(buffer);
		CloseHandle(token);
		return NO;
	}
	CloseHandle(token);
	outSID->buffer = buffer;
	if (infoClass == TokenUser) outSID->sid = ((TOKEN_USER *)buffer)->User.Sid;
	else if (infoClass == TokenOwner) outSID->sid = ((TOKEN_OWNER *)buffer)->Owner;
	else {
		free(buffer);
		memset(outSID, 0, sizeof(*outSID));
		return NO;
	}
	return outSID->sid != NULL;
}

static BOOL MADWinTokenIsAdministratorsMember(PSID administrators) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, TokenGroups, NULL, 0, &needed);
	BOOL member = NO;
	if (needed > 0) {
		BYTE *buffer = calloc(1, needed);
		if (buffer != NULL) {
			if (GetTokenInformation(token, TokenGroups, buffer, needed, &needed)) {
				TOKEN_GROUPS *groups = (TOKEN_GROUPS *)buffer;
				for (DWORD i = 0; i < groups->GroupCount; i++) {
					if (EqualSid(groups->Groups[i].Sid, administrators)) {
						member = YES;
						break;
					}
				}
			}
			free(buffer);
		}
	}
	CloseHandle(token);
	return member;
}

typedef struct {
	MADWinSidBuffer user;
	MADWinSidBuffer defaultOwner;
	BYTE systemStorage[SECURITY_MAX_SID_SIZE];
	PSID system;
	BYTE adminStorage[SECURITY_MAX_SID_SIZE];
	PSID administrators;
	BOOL userIsAdministratorMember;
} MADWinIdentity;

static BOOL MADWinIdentityInit(MADWinIdentity *identity) {
	memset(identity, 0, sizeof(*identity));
	identity->system = identity->systemStorage;
	identity->administrators = identity->adminStorage;
	if (!MADWinCopyTokenSid(TokenUser, &identity->user)) return NO;
	if (!MADWinCopyTokenSid(TokenOwner, &identity->defaultOwner)) {
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	DWORD size = (DWORD)sizeof(identity->systemStorage);
	if (!CreateWellKnownSid(WinLocalSystemSid, NULL, identity->system, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	size = (DWORD)sizeof(identity->adminStorage);
	if (!CreateWellKnownSid(WinBuiltinAdministratorsSid, NULL, identity->administrators, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	identity->userIsAdministratorMember = MADWinTokenIsAdministratorsMember(identity->administrators);
	return YES;
}

static void MADWinIdentityFree(MADWinIdentity *identity) {
	if (identity == NULL) return;
	MADWinSidBufferFree(&identity->defaultOwner);
	MADWinSidBufferFree(&identity->user);
}

static BOOL MADWinSidIsAllowed(PSID sid, const MADWinIdentity *identity) {
	return sid != NULL &&
		(EqualSid(sid, identity->user.sid) ||
		 EqualSid(sid, identity->system) ||
		 EqualSid(sid, identity->administrators));
}

static BOOL MADWinOwnerIsAcceptable(PSID owner, const MADWinIdentity *identity) {
	if (owner == NULL) return NO;
	if (EqualSid(owner, identity->user.sid)) return YES;
	if (EqualSid(owner, identity->defaultOwner.sid) &&
		(EqualSid(identity->defaultOwner.sid, identity->user.sid) ||
		 EqualSid(identity->defaultOwner.sid, identity->administrators))) return YES;
	if (identity->userIsAdministratorMember && EqualSid(owner, identity->administrators)) return YES;
	return NO;
}

static wchar_t *MADWinWidePath(NSString *path) {
	if (path.length == 0) return NULL;
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	for (wchar_t *p = wide; *p != L'\0'; p++) {
		if (*p == L'/') *p = L'\\';
	}
	return wide;
}

static BOOL MADWinEnsureLocalAclVolume(const wchar_t *wideProbePath, NSString *errorPath, NSError **error) {
	if (wideProbePath == NULL || wideProbePath[0] == L'\0') {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", errorPath, nil);
		return NO;
	}
	if (wideProbePath[0] == L'\\' && wideProbePath[1] == L'\\') {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; UNC and network locations are refused.", errorPath, nil);
		return NO;
	}
	wchar_t volumeRoot[MAX_PATH + 1];
	memset(volumeRoot, 0, sizeof(volumeRoot));
	if (!GetVolumePathNameW(wideProbePath, volumeRoot, MAX_PATH)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The result cache volume could not be resolved.", errorPath, (int)code);
		return NO;
	}
	UINT driveType = GetDriveTypeW(volumeRoot);
	if (driveType == DRIVE_REMOTE || driveType == DRIVE_UNKNOWN || driveType == DRIVE_NO_ROOT_DIR) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; network, mapped and roamed locations are refused.", errorPath, nil);
		return NO;
	}
	DWORD fileSystemFlags = 0;
	if (!GetVolumeInformationW(volumeRoot, NULL, 0, NULL, NULL, &fileSystemFlags, NULL, 0)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The result cache filesystem capabilities could not be read.", errorPath, (int)code);
		return NO;
	}
	if ((fileSystemFlags & FILE_PERSISTENT_ACLS) == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The result cache filesystem does not enforce persistent Windows ACLs; MAD refuses to store results there.", errorPath, nil);
		return NO;
	}
	return YES;
}

static BOOL MADWinEnsureParentDirectory(NSString *path, NSError **error) {
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length == 0 || [parent isEqualToString: path]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path has no parent directory.", path, nil);
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDir = NO;
	if ([fileManager fileExistsAtPath: parent isDirectory: &isDir]) {
		if (!isDir) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"The parent of the MAD result cache path is not a directory.", parent, nil);
			return NO;
		}
		return YES;
	}
	NSError *createError = nil;
	if (![fileManager createDirectoryAtPath: parent withIntermediateDirectories: YES attributes: nil error: &createError]) {
		if (error) *error = createError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache parent directory could not be created.", parent, nil);
		return NO;
	}
	return YES;
}

static BOOL MADWinMakePrivateSecurityAttributes(const MADWinIdentity *identity,
												BOOL isDirectory,
												SECURITY_ATTRIBUTES *outAttributes,
												PSECURITY_DESCRIPTOR *outDescriptor,
												NSError **error,
												NSString *path) {
	LPWSTR userString = NULL;
	if (!ConvertSidToStringSidW(identity->user.sid, &userString)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The current user SID could not be formatted for cache protection.", path, (int)code);
		return NO;
	}
	wchar_t sddl[1024];
	int count = isDirectory
		? swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;OICI;FA;;;%ls)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)",
			userString, userString, userString)
		: swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;;FA;;;%ls)(A;;FA;;;SY)(A;;FA;;;BA)",
			userString, userString, userString);
	LocalFree(userString);
	if (count < 0 || count >= 1024) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache security descriptor could not be formatted.", path, nil);
		return NO;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, NULL)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The private access control for the result cache could not be prepared.", path, (int)code);
		return NO;
	}
	outAttributes->nLength = sizeof(SECURITY_ATTRIBUTES);
	outAttributes->lpSecurityDescriptor = descriptor;
	outAttributes->bInheritHandle = FALSE;
	if (outDescriptor != NULL) *outDescriptor = descriptor;
	return YES;
}

static HANDLE MADWinOpenExistingObject(const wchar_t *widePath,
									   BOOL isDirectory,
									   BOOL writeDACL,
									   BOOL *outAccessDenied,
									   NSError **error,
									   NSString *path) {
	if (outAccessDenied != NULL) *outAccessDenied = NO;
	DWORD attributes = GetFileAttributesW(widePath);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be inspected.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache entry is a reparse point; it was refused without following or modifying its target.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	if (isDirectory != ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"A non-directory file occupies the MAD result cache directory path; it was left unchanged."
						: @"A non-regular file occupies the MAD result cache file path; it was left unchanged.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	DWORD access = READ_CONTROL | (writeDACL ? WRITE_DAC : 0);
	HANDLE handle = CreateFileW(widePath, access,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	if (handle == INVALID_HANDLE_VALUE) {
		DWORD code = GetLastError();
		if (writeDACL && (code == ERROR_ACCESS_DENIED || code == ERROR_PRIVILEGE_NOT_HELD)) {
			if (outAccessDenied != NULL) *outAccessDenied = YES;
		}
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be opened.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	BY_HANDLE_FILE_INFORMATION info;
	memset(&info, 0, sizeof(info));
	if (!GetFileInformationByHandle(handle, &info)) {
		DWORD code = GetLastError();
		CloseHandle(handle);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be inspected.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	if ((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
		(isDirectory != ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) ||
		GetFileType(handle) != FILE_TYPE_DISK) {
		CloseHandle(handle);
		if (error) *error = MADPrivateError((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
			? MADPrivateStorageErrorSymbolicLink : MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache entry changed type or became a reparse point; it was refused.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	return handle;
}

static BOOL MADWinCheckOrTightenHandle(HANDLE handle,
									   NSString *path,
									   BOOL isDirectory,
									   BOOL tighten,
									   const MADWinIdentity *identity,
									   BOOL *outWasPrivate,
									   NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	PSID owner = NULL;
	PACL dacl = NULL;
	PSECURITY_DESCRIPTOR sd = NULL;
	DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &sd);
	if (result != ERROR_SUCCESS) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security descriptor could not be read.", path, (int)result);
		return NO;
	}
	if (!MADWinOwnerIsAcceptable(owner, identity)) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another account and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	SECURITY_DESCRIPTOR_CONTROL control = 0;
	DWORD revision = 0;
	if (!GetSecurityDescriptorControl(sd, &control, &revision)) {
		DWORD code = GetLastError();
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security controls could not be read.", path, (int)code);
		return NO;
	}
	BOOL protectedDACL = (control & SE_DACL_PROTECTED) != 0;
	BOOL needsRepair = NO;
	BOOL unsupported = NO;
	if (dacl == NULL) {
		needsRepair = YES;
	} else if (dacl->AceCount == 0) {
		// An empty (not NULL) DACL denies every principal; it is already private.
		if (outWasPrivate != NULL) *outWasPrivate = YES;
		LocalFree(sd);
		return YES;
	} else {
		for (WORD i = 0; i < dacl->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(dacl, i, &acePointer) || acePointer == NULL) {
				unsupported = YES;
				break;
			}
			PACE_HEADER header = (PACE_HEADER)acePointer;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_ALLOWED_ACE *)acePointer)->SidStart;
				if (!MADWinSidIsAllowed(sid, identity)) needsRepair = YES;
			} else if (header->AceType == ACCESS_DENIED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_DENIED_ACE *)acePointer)->SidStart;
				if (sid == NULL) unsupported = YES;
			} else {
				unsupported = YES;
			}
		}
	}
	if (unsupported) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache has an access-control entry that cannot be examined safely.", path, nil);
		return NO;
	}
	// A file is private when its DACL grants only the allowed principals; a
	// directory additionally needs a protected DACL so newly created children
	// cannot inherit broader grants from a parent container.
	BOOL wasPrivate = !needsRepair && (isDirectory ? protectedDACL : YES);
	if (outWasPrivate != NULL) *outWasPrivate = wasPrivate;
	if (!tighten || wasPrivate) {
		LocalFree(sd);
		return YES;
	}
	if (isDirectory && !MADPrivateIsRecognizedManagedDirectoryName(path.lastPathComponent)) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing directory is not a recognized MAD-managed result namespace; it was left unchanged.", path, nil);
		return NO;
	}
	// Rebuild a protected DACL that keeps only owner/SYSTEM/Administrators
	// ALLOW entries and all recognised DENY entries.  A NULL DACL (everyone)
	// is replaced with the owner-private default set.
	DWORD maxEntries = 4;
	if (dacl != NULL) {
		ACL_SIZE_INFORMATION aclInfo;
		memset(&aclInfo, 0, sizeof(aclInfo));
		if (GetAclInformation(dacl, &aclInfo, sizeof(aclInfo), AclSizeInformation)) {
			maxEntries = (DWORD)aclInfo.AceCount + 3;
		}
	}
	EXPLICIT_ACCESS_W *entries = calloc((size_t)maxEntries, sizeof(EXPLICIT_ACCESS_W));
	if (entries == NULL) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The reduced access control for the result cache could not be allocated.", path, nil);
		return NO;
	}
	size_t entryCount = 0;
	if (dacl == NULL) {
		PSID sids[3] = { identity->user.sid, identity->system, identity->administrators };
		for (size_t i = 0; i < 3; i++) {
			EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
			entry->grfAccessPermissions = FILE_ALL_ACCESS;
			entry->grfAccessMode = GRANT_ACCESS;
			entry->grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
			entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
			entry->Trustee.TrusteeType = (i == 0) ? TRUSTEE_IS_USER : TRUSTEE_IS_WELL_KNOWN_GROUP;
			entry->Trustee.ptstrName = (LPWSTR)sids[i];
		}
	} else {
		for (WORD i = 0; i < dacl->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(dacl, i, &acePointer) || acePointer == NULL) continue;
			PACE_HEADER header = (PACE_HEADER)acePointer;
			PSID sid = NULL;
			DWORD mask = 0;
			ACCESS_MODE mode = GRANT_ACCESS;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				ACCESS_ALLOWED_ACE *ace = (ACCESS_ALLOWED_ACE *)acePointer;
				sid = (PSID)&ace->SidStart;
				mask = ace->Mask;
				mode = GRANT_ACCESS;
				if (!MADWinSidIsAllowed(sid, identity)) continue;
			} else if (header->AceType == ACCESS_DENIED_ACE_TYPE) {
				ACCESS_DENIED_ACE *ace = (ACCESS_DENIED_ACE *)acePointer;
				sid = (PSID)&ace->SidStart;
				mask = ace->Mask;
				mode = DENY_ACCESS;
			} else {
				continue;
			}
			DWORD inheritance = header->AceFlags &
				(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE | NO_PROPAGATE_INHERIT_ACE | INHERIT_ONLY_ACE);
			if (isDirectory && mode == GRANT_ACCESS && inheritance == 0) {
				inheritance = OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE;
			}
			if (!isDirectory) inheritance = 0;
			EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
			entry->grfAccessPermissions = mask;
			entry->grfAccessMode = mode;
			entry->grfInheritance = inheritance;
			entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
			entry->Trustee.TrusteeType = TRUSTEE_IS_UNKNOWN;
			entry->Trustee.ptstrName = (LPWSTR)sid;
		}
		if (entryCount == 0) {
			// Only foreign ALLOW entries remained: replace them with the
			// owner-private default set (never leaving a NULL DACL).
			PSID sids[3] = { identity->user.sid, identity->system, identity->administrators };
			for (size_t i = 0; i < 3; i++) {
				EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
				entry->grfAccessPermissions = FILE_ALL_ACCESS;
				entry->grfAccessMode = GRANT_ACCESS;
				entry->grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
				entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
				entry->Trustee.TrusteeType = (i == 0) ? TRUSTEE_IS_USER : TRUSTEE_IS_WELL_KNOWN_GROUP;
				entry->Trustee.ptstrName = (LPWSTR)sids[i];
			}
		}
	}
	PACL newDACL = NULL;
	result = SetEntriesInAclW((ULONG)entryCount, entries, NULL, &newDACL);
	free(entries);
	if (result != ERROR_SUCCESS || newDACL == NULL) {
		if (newDACL != NULL) LocalFree(newDACL);
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(@"The reduced access-control list for the result cache could not be built.", path, (int)result);
		return NO;
	}
	// Set the protected DACL through the open handle without a tree-wide
	// inheritance rewrite. SetSecurityInfo/SetNamedSecurityInfo propagate
	// removed inheritable ACEs to existing children, which would alter
	// unrelated siblings; recognized managed artifacts are tightened one
	// level by the caller instead, matching the POSIX repair policy. New
	// children inherit the protected DACL normally.
	SECURITY_DESCRIPTOR absoluteDACL;
	BOOL setOK = InitializeSecurityDescriptor(&absoluteDACL, SECURITY_DESCRIPTOR_REVISION) &&
		SetSecurityDescriptorDacl(&absoluteDACL, TRUE, newDACL, FALSE) &&
		SetSecurityDescriptorControl(&absoluteDACL, SE_DACL_PROTECTED, SE_DACL_PROTECTED);
	DWORD setError = setOK ? 0 : GetLastError();
	BYTE *relativeDACL = NULL;
	if (setOK) {
		DWORD relativeSize = 0;
		if (!MakeSelfRelativeSD(&absoluteDACL, NULL, &relativeSize) &&
			GetLastError() != ERROR_INSUFFICIENT_BUFFER) {
			setOK = NO;
			setError = GetLastError();
		} else if (relativeSize == 0) {
			setOK = NO;
			setError = ERROR_INVALID_PARAMETER;
		} else {
			relativeDACL = (BYTE *)malloc((size_t)relativeSize);
			if (relativeDACL == NULL) {
				setOK = NO;
				setError = ERROR_NOT_ENOUGH_MEMORY;
			} else if (!MakeSelfRelativeSD(&absoluteDACL, (PSECURITY_DESCRIPTOR)relativeDACL, &relativeSize)) {
				setOK = NO;
				setError = GetLastError();
			}
		}
	}
	if (setOK) {
		if (!SetKernelObjectSecurity(handle,
			DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
			(PSECURITY_DESCRIPTOR)relativeDACL)) {
			setOK = NO;
			setError = GetLastError();
		}
	}
	free(relativeDACL);
	LocalFree(newDACL);
	if (!setOK) {
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(
			@"The MAD result cache permissions could not be restricted to the current user; existing files were preserved.",
			path, (int)setError);
		return NO;
	}
	PSID verifyOwner = NULL;
	PACL verifyDACL = NULL;
	PSECURITY_DESCRIPTOR verifySD = NULL;
	result = GetSecurityInfo(handle, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&verifyOwner, NULL, &verifyDACL, NULL, &verifySD);
	BOOL verified = (result == ERROR_SUCCESS) && MADWinOwnerIsAcceptable(verifyOwner, identity) &&
		verifyDACL != NULL;
	if (verified) {
		SECURITY_DESCRIPTOR_CONTROL verifyControl = 0;
		DWORD verifyRevision = 0;
		if (!GetSecurityDescriptorControl(verifySD, &verifyControl, &verifyRevision) ||
			(verifyControl & SE_DACL_PROTECTED) == 0) verified = NO;
		for (WORD i = 0; verified && i < verifyDACL->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(verifyDACL, i, &acePointer) || acePointer == NULL) {
				verified = NO;
				break;
			}
			PACE_HEADER header = (PACE_HEADER)acePointer;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_ALLOWED_ACE *)acePointer)->SidStart;
				if (!MADWinSidIsAllowed(sid, identity)) {
					verified = NO;
					break;
				}
			} else if (header->AceType != ACCESS_DENIED_ACE_TYPE) {
				verified = NO;
				break;
			}
		}
	}
	if (verifySD != NULL) LocalFree(verifySD);
	LocalFree(sd);
	if (!verified) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache could not be verified as owner-private.", path, nil);
		return NO;
	}
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	return YES;
}

static BOOL MADWinPrepareFileWithIdentity(NSString *path, const MADWinIdentity *identity,
										  BOOL create, NSError **error);

static BOOL MADWinPrepareDirectory(NSString *path, BOOL create, BOOL scanChildren,
								   NSError **error) {
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD attrCode = GetLastError();
		if (attrCode != ERROR_FILE_NOT_FOUND && attrCode != ERROR_PATH_NOT_FOUND) {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be inspected.", path, (int)attrCode);
			free(wide);
			return NO;
		}
		if (!create) {
			free(wide);
			return YES;
		}
		if (!MADWinEnsureParentDirectory(path, error)) {
			free(wide);
			return NO;
		}
		MADWinIdentity identity;
		if (!MADWinIdentityInit(&identity)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
				@"The current Windows user identity could not be read for cache protection.", path, nil);
			free(wide);
			return NO;
		}
		NSString *parent = path.stringByDeletingLastPathComponent;
		wchar_t *wideParent = MADWinWidePath(parent);
		BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, error);
		free(wideParent);
		if (!volumeOK) {
			MADWinIdentityFree(&identity);
			free(wide);
			return NO;
		}
		SECURITY_ATTRIBUTES sa;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		if (!MADWinMakePrivateSecurityAttributes(&identity, YES, &sa, &descriptor, error, path)) {
			MADWinIdentityFree(&identity);
			free(wide);
			return NO;
		}
		BOOL created = CreateDirectoryW(wide, &sa) != 0;
		DWORD createCode = created ? 0 : GetLastError();
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (!created) {
			if (createCode == ERROR_ALREADY_EXISTS) {
				free(wide);
				return MADWinPrepareDirectory(path, NO, scanChildren, error);
			}
			if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be created privately.", path, (int)createCode);
			free(wide);
			return NO;
		}
		// Fall through to validate the newly created directory before use.
	} else {
		if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache directory is a reparse point; it was refused without following or modifying its target.", path, nil);
			free(wide);
			return NO;
		}
		if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
			free(wide);
			return NO;
		}
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		free(wide);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	wchar_t *wideParent = MADWinWidePath(parent);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, error);
	free(wideParent);
	if (!volumeOK) {
		MADWinIdentityFree(&identity);
		free(wide);
		return NO;
	}
	BOOL accessDenied = NO;
	HANDLE handle = MADWinOpenExistingObject(wide, YES, YES, &accessDenied, error, path);
	if (handle == INVALID_HANDLE_VALUE && accessDenied) {
		NSError *ignored = nil;
		HANDLE readHandle = MADWinOpenExistingObject(wide, YES, NO, NULL, &ignored, path);
		if (readHandle != INVALID_HANDLE_VALUE) {
			BOOL wasPrivate = NO;
			BOOL privateOK = MADWinCheckOrTightenHandle(readHandle, path, YES, NO, &identity, &wasPrivate, &ignored);
			CloseHandle(readHandle);
			MADWinIdentityFree(&identity);
			free(wide);
			if (privateOK && wasPrivate) return YES;
		}
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache directory is not owner-private and its permissions cannot be changed.", path, nil);
		return NO;
	}
	if (handle == INVALID_HANDLE_VALUE) {
		MADWinIdentityFree(&identity);
		free(wide);
		return NO;
	}
	BOOL wasPrivate = NO;
	NSError *localError = nil;
	BOOL ok = MADWinCheckOrTightenHandle(handle, path, YES, YES, &identity, &wasPrivate, &localError);
	CloseHandle(handle);
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache directory could not be made owner-private.", path, nil);
	}
	if (ok && !wasPrivate && scanChildren) {
		NSString *pattern = [path stringByAppendingPathComponent: @"*"];
		wchar_t *widePattern = MADWinWidePath(pattern);
		if (widePattern == NULL) {
			ok = NO;
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The MAD result cache directory could not be enumerated.", path, nil);
		} else {
			WIN32_FIND_DATAW findData;
			HANDLE findHandle = FindFirstFileW(widePattern, &findData);
			DWORD findStartError = findHandle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
			free(widePattern);
			if (findHandle != INVALID_HANDLE_VALUE) {
				do {
					NSString *name = [[NSString alloc] initWithCharacters: findData.cFileName
																   length: wcslen(findData.cFileName)];
					if (name.length == 0 || [name isEqualToString: @"."] || [name isEqualToString: @".."]) continue;
					BOOL isDirectoryEntry = (findData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
					BOOL isReparseEntry = (findData.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
					if (isReparseEntry) continue;
					if (isDirectoryEntry) {
						if (MADPrivateIsManagedSubdirectoryName(name)) {
							NSString *childPath = [path stringByAppendingPathComponent: name];
							ok = MADWinPrepareDirectory(childPath, NO, NO, error);
						}
						continue;
					}
					if (MADPrivateIsManagedArtifactName(name)) {
						NSString *childPath = [path stringByAppendingPathComponent: name];
						ok = MADWinPrepareFileWithIdentity(childPath, &identity, NO, error);
					}
					if (!ok) break;
				} while (FindNextFileW(findHandle, &findData));
				DWORD findError = GetLastError();
				if (ok && findError != ERROR_NO_MORE_FILES) {
					if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be enumerated.", path, (int)findError);
					ok = NO;
				}
				FindClose(findHandle);
			} else if (findStartError != ERROR_FILE_NOT_FOUND && findStartError != ERROR_NO_MORE_FILES) {
				ok = NO;
				if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be enumerated.", path, (int)findStartError);
			}
		}
	}
	MADWinIdentityFree(&identity);
	free(wide);
	return ok;
}

static BOOL MADWinPrepareFileWithIdentity(NSString *path, const MADWinIdentity *identity,
										  BOOL create, NSError **error) {
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD attrCode = GetLastError();
		if (attrCode != ERROR_FILE_NOT_FOUND && attrCode != ERROR_PATH_NOT_FOUND) {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, (int)attrCode);
			free(wide);
			return NO;
		}
		if (!create) {
			free(wide);
			return YES;
		}
		NSString *parent = path.stringByDeletingLastPathComponent;
		BOOL parentIsDir = NO;
		if (parent.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &parentIsDir] || !parentIsDir) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
			return NO;
		}
		wchar_t *wideParent = MADWinWidePath(parent);
		BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, error);
		free(wideParent);
		if (!volumeOK) {
			free(wide);
			return NO;
		}
		SECURITY_ATTRIBUTES sa;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		if (!MADWinMakePrivateSecurityAttributes(identity, NO, &sa, &descriptor, error, path)) {
			free(wide);
			return NO;
		}
		HANDLE created = CreateFileW(wide, GENERIC_WRITE | READ_CONTROL,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa, CREATE_NEW,
			FILE_ATTRIBUTE_NORMAL, NULL);
		DWORD createCode = created == INVALID_HANDLE_VALUE ? GetLastError() : 0;
		LocalFree(descriptor);
		if (created == INVALID_HANDLE_VALUE) {
			if (createCode == ERROR_FILE_EXISTS || createCode == ERROR_ALREADY_EXISTS) {
				free(wide);
				return MADWinPrepareFileWithIdentity(path, identity, NO, error);
			}
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be created privately.", path, (int)createCode);
			free(wide);
			return NO;
		}
		BOOL ok = MADWinCheckOrTightenHandle(created, path, NO, YES, identity, NULL, error);
		CloseHandle(created);
		if (!ok) DeleteFileW(wide);
		free(wide);
		return ok;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache file is a reparse point; it was refused without following or modifying its target.", path, nil);
		return NO;
	}
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	wchar_t *wideParent = MADWinWidePath(parent);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, error);
	free(wideParent);
	if (!volumeOK) {
		free(wide);
		return NO;
	}
	BOOL accessDenied = NO;
	HANDLE handle = MADWinOpenExistingObject(wide, NO, YES, &accessDenied, error, path);
	if (handle == INVALID_HANDLE_VALUE && accessDenied) {
		NSError *ignored = nil;
		HANDLE readHandle = MADWinOpenExistingObject(wide, NO, NO, NULL, &ignored, path);
		if (readHandle != INVALID_HANDLE_VALUE) {
			BOOL wasPrivate = NO;
			BOOL privateOK = MADWinCheckOrTightenHandle(readHandle, path, NO, NO, identity, &wasPrivate, &ignored);
			CloseHandle(readHandle);
			free(wide);
			if (privateOK && wasPrivate) return YES;
		}
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache file is not owner-private and its permissions cannot be changed.", path, nil);
		return NO;
	}
	if (handle == INVALID_HANDLE_VALUE) {
		free(wide);
		return NO;
	}
	BOOL ok = MADWinCheckOrTightenHandle(handle, path, NO, YES, identity, NULL, error);
	CloseHandle(handle);
	free(wide);
	return ok;
}

static BOOL MADWinPrepareFile(NSString *path, BOOL create, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	BOOL ok = MADWinPrepareFileWithIdentity(path, &identity, create, error);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinPrepareDirectoryTopLevel(NSString *path, BOOL create, NSError **error) {
	return MADWinPrepareDirectory(path, create, YES, error);
}

static BOOL MADWinValidateDestination(NSString *path, const MADWinIdentity *identity, NSError **error) {
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *leaf = path.lastPathComponent;
	if (parent.length == 0 || leaf.length == 0 || [leaf isEqualToString: @"."] || [leaf isEqualToString: @".."]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is invalid.", path, nil);
		return NO;
	}
	BOOL parentIsDir = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &parentIsDir] || !parentIsDir) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorNotDirectory,
			@"The parent directory for a MAD result cache file does not exist.", path, nil);
		return NO;
	}
	wchar_t *wideParent = MADWinWidePath(parent);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent, path, error);
	free(wideParent);
	if (!volumeOK) return NO;
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes != INVALID_FILE_ATTRIBUTES) {
		if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file destination is a reparse point; it was refused without following its target.", path, nil);
			return NO;
		}
		if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", path, nil);
			return NO;
		}
		BOOL accessDenied = NO;
		NSError *ignored = nil;
		HANDLE handle = MADWinOpenExistingObject(wide, NO, NO, &accessDenied, &ignored, path);
		free(wide);
		if (handle == INVALID_HANDLE_VALUE) {
			if (error) *error = ignored ?: MADPrivateError(MADPrivateStorageErrorIO,
				@"The MAD result cache file destination could not be opened.", path, nil);
			return NO;
		}
		PSID owner = NULL;
		PSECURITY_DESCRIPTOR sd = NULL;
		DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			&owner, NULL, NULL, NULL, &sd);
		CloseHandle(handle);
		BOOL ownerOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(owner, identity);
		if (sd != NULL) LocalFree(sd);
		if (!ownerOK) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The MAD result cache file destination is owned by another account.", path, nil);
			return NO;
		}
	} else {
		DWORD code = GetLastError();
		free(wide);
		if (code != ERROR_FILE_NOT_FOUND) {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file destination could not be inspected.", path, (int)code);
			return NO;
		}
	}
	return YES;
}

static BOOL MADWinWriteDataPrivate(NSData *data, NSString *path, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	if (!MADWinValidateDestination(path, &identity, error)) {
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	NSString *tempPath = [parent stringByAppendingPathComponent: tempName];
	wchar_t *wideTemp = MADWinWidePath(tempPath);
	wchar_t *wideDest = MADWinWidePath(path);
	if (wideTemp == NULL || wideDest == NULL) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path cannot be represented.", path, nil);
		return NO;
	}
	SECURITY_ATTRIBUTES sa;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityAttributes(&identity, NO, &sa, &descriptor, error, path)) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		return NO;
	}
	HANDLE handle = CreateFileW(wideTemp, GENERIC_WRITE | READ_CONTROL, 0, &sa, CREATE_NEW,
		FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD createCode = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	LocalFree(descriptor);
	if (handle == INVALID_HANDLE_VALUE) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, (int)createCode);
		return NO;
	}
	BOOL ok = MADWinCheckOrTightenHandle(handle, tempPath, NO, YES, &identity, NULL, error);
	const uint8_t *bytes = data.bytes;
	NSUInteger total = data.length;
	NSUInteger written = 0;
	while (ok && written < total) {
		DWORD chunk = (DWORD)((total - written) > 0x10000000UL ? 0x10000000UL : (total - written));
		DWORD wrote = 0;
		if (!WriteFile(handle, bytes + written, chunk, &wrote, NULL) || wrote == 0) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be written.", path, (int)code);
			ok = NO;
			break;
		}
		written += wrote;
	}
	if (!CloseHandle(handle) && ok) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be closed.", path, (int)GetLastError());
		ok = NO;
	}
	if (ok) {
		if (!MoveFileExW(wideTemp, wideDest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, (int)code);
			ok = NO;
		}
	}
	if (!ok) DeleteFileW(wideTemp);
	free(wideTemp);
	free(wideDest);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinCopyFilePrivate(NSString *sourcePath, NSString *destinationPath, BOOL durable, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", sourcePath, nil);
		return NO;
	}
	wchar_t *wideSource = MADWinWidePath(sourcePath);
	if (wideSource == NULL) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The source result file path cannot be represented.", sourcePath, nil);
		return NO;
	}
	DWORD sourceAttributes = GetFileAttributesW(wideSource);
	if (sourceAttributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"The source result file could not be inspected.", sourcePath, (int)code);
		return NO;
	}
	if (sourceAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The source result file is a reparse point; it was refused without following its target.", sourcePath, nil);
		return NO;
	}
	if (sourceAttributes & FILE_ATTRIBUTE_DIRECTORY) {
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The source result file is not a regular file.", sourcePath, nil);
		return NO;
	}
	HANDLE sourceHandle = CreateFileW(wideSource, GENERIC_READ | READ_CONTROL,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wideSource);
	if (sourceHandle == INVALID_HANDLE_VALUE) {
		DWORD code = GetLastError();
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"The source result file could not be opened.", sourcePath, (int)code);
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION sourceInfo;
	memset(&sourceInfo, 0, sizeof(sourceInfo));
	BOOL sourceOK = GetFileInformationByHandle(sourceHandle, &sourceInfo) &&
		!(sourceInfo.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) &&
		GetFileType(sourceHandle) == FILE_TYPE_DISK;
	if (sourceOK) {
		PSID sourceOwner = NULL;
		PSECURITY_DESCRIPTOR sourceSD = NULL;
		DWORD result = GetSecurityInfo(sourceHandle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			&sourceOwner, NULL, NULL, NULL, &sourceSD);
		sourceOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(sourceOwner, &identity);
		if (sourceSD != NULL) LocalFree(sourceSD);
	}
	if (!sourceOK) {
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The source result file is not a current-user-owned regular file.", sourcePath, nil);
		return NO;
	}
	if (!MADWinValidateDestination(destinationPath, &identity, error)) {
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSString *parent = destinationPath.stringByDeletingLastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	NSString *tempPath = [parent stringByAppendingPathComponent: tempName];
	wchar_t *wideTemp = MADWinWidePath(tempPath);
	wchar_t *wideDest = MADWinWidePath(destinationPath);
	if (wideTemp == NULL || wideDest == NULL) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path cannot be represented.", destinationPath, nil);
		return NO;
	}
	SECURITY_ATTRIBUTES sa;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityAttributes(&identity, NO, &sa, &descriptor, error, destinationPath)) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		return NO;
	}
	HANDLE handle = CreateFileW(wideTemp, GENERIC_WRITE | READ_CONTROL, 0, &sa, CREATE_NEW,
		FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD createCode = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	LocalFree(descriptor);
	if (handle == INVALID_HANDLE_VALUE) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result copy.", destinationPath, (int)createCode);
		return NO;
	}
	BOOL ok = MADWinCheckOrTightenHandle(handle, tempPath, NO, YES, &identity, NULL, error);
	const size_t bufferSize = 256 * 1024;
	uint8_t *buffer = ok ? malloc(bufferSize) : NULL;
	if (ok && buffer == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"A copy buffer for the MAD result cache file could not be allocated.", destinationPath, nil);
		ok = NO;
	}
	while (ok) {
		DWORD got = 0;
		if (!ReadFile(sourceHandle, buffer, (DWORD)bufferSize, &got, NULL)) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The source result file could not be read.", sourcePath, (int)code);
			ok = NO;
			break;
		}
		if (got == 0) break;
		DWORD offset = 0;
		while (offset < got) {
			DWORD wrote = 0;
			if (!WriteFile(handle, buffer + offset, got - offset, &wrote, NULL) || wrote == 0) {
				DWORD code = GetLastError();
				if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be written.", destinationPath, (int)code);
				ok = NO;
				break;
			}
			offset += wrote;
		}
	}
	free(buffer);
	CloseHandle(sourceHandle);
	if (ok && durable && !FlushFileBuffers(handle)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", destinationPath, (int)code);
		ok = NO;
	}
	if (!CloseHandle(handle) && ok) {
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be closed.", destinationPath, (int)GetLastError());
		ok = NO;
	}
	if (ok) {
		if (!MoveFileExW(wideTemp, wideDest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", destinationPath, (int)code);
			ok = NO;
		}
	}
	if (!ok) DeleteFileW(wideTemp);
	free(wideTemp);
	free(wideDest);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinDirectoryIsPrivate(NSString *path) {
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) return NO;
	NSString *parent = path.stringByDeletingLastPathComponent;
	wchar_t *wideParent = MADWinWidePath(parent);
	NSError *ignored = nil;
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &ignored);
	free(wideParent);
	if (!volumeOK) {
		free(wide);
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		free(wide);
		return NO;
	}
	HANDLE handle = MADWinOpenExistingObject(wide, YES, NO, NULL, &ignored, path);
	free(wide);
	BOOL answer = NO;
	if (handle != INVALID_HANDLE_VALUE) {
		BOOL wasPrivate = NO;
		if (MADWinCheckOrTightenHandle(handle, path, YES, NO, &identity, &wasPrivate, &ignored)) {
			answer = wasPrivate;
		}
		CloseHandle(handle);
	}
	MADWinIdentityFree(&identity);
	return answer;
}

static BOOL MADWinFileIsPrivate(NSString *path) {
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) return NO;
	NSString *parent = path.stringByDeletingLastPathComponent;
	wchar_t *wideParent = MADWinWidePath(parent);
	NSError *ignored = nil;
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &ignored);
	free(wideParent);
	if (!volumeOK) {
		free(wide);
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		free(wide);
		return NO;
	}
	HANDLE handle = MADWinOpenExistingObject(wide, NO, NO, NULL, &ignored, path);
	free(wide);
	BOOL answer = NO;
	if (handle != INVALID_HANDLE_VALUE) {
		BOOL wasPrivate = NO;
		if (MADWinCheckOrTightenHandle(handle, path, NO, NO, &identity, &wasPrivate, &ignored)) {
			answer = wasPrivate;
		}
		CloseHandle(handle);
	}
	MADWinIdentityFree(&identity);
	return answer;
}

#endif

#pragma mark - Public surface

@implementation MADPrivateStorage

+ (BOOL)prepareManagedDirectoryAtURL:(NSURL *)directoryURL
					 createIfMissing:(BOOL)createIfMissing
							   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (!MADPrivateValidateURL(directoryURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf; it was not modified.", path, nil);
		return NO;
	}
	if (!MADPrivatePathIsUnderSupportedManagedRoot(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache directory is not inside a supported cache or temporary root; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinPrepareDirectoryTopLevel(path, createIfMissing, &localError);
#else
	BOOL ok = MADPosixPrepareDirectory(path, createIfMissing, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache directory could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)prepareManagedFileAtURL:(NSURL *)fileURL
				createIfMissing:(BOOL)createIfMissing
						  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinPrepareFile(path, createIfMissing, &localError);
#else
	BOOL ok = MADPosixPrepareFile(path, createIfMissing, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)writePrivateData:(NSData *)data
				   toURL:(NSURL *)fileURL
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (data == nil) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"No data was supplied for the private result cache file.", nil, nil);
		return NO;
	}
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinWriteDataPrivate(data, path, &localError);
#else
	BOOL ok = MADPosixWriteDataPrivate(data, path, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be written privately.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self copyPrivateFileAtURL: sourceURL toURL: destinationURL durable: NO error: error];
}

+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					 durable:(BOOL)durable
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *sourcePath = nil;
	NSString *destinationPath = nil;
	if (!MADPrivateValidateURL(sourceURL, &sourcePath, &localError) ||
		!MADPrivateValidateURL(destinationURL, &destinationPath, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(destinationPath)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file destination is not managed storage; it was not modified.", destinationPath, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinCopyFilePrivate(sourcePath, destinationPath, durable, &localError);
#else
	BOOL ok = MADPosixCopyFilePrivate(sourcePath, destinationPath, durable, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be copied privately.", destinationPath, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)managedDirectoryIsPrivateAtURL:(NSURL *)directoryURL {
	NSString *path = nil;
	if (!MADPrivateValidateURL(directoryURL, &path, NULL)) return NO;
	if (MADPrivatePathIsProtectedContainer(path)) return NO;
#if defined(_WIN32)
	return MADWinDirectoryIsPrivate(path);
#else
	return MADPosixDirectoryIsPrivate(path);
#endif
}

+ (BOOL)managedFileIsPrivateAtURL:(NSURL *)fileURL {
	NSString *path = nil;
	if (!MADPrivateValidateURL(fileURL, &path, NULL)) return NO;
	if (MADPrivatePathIsProtectedContainer(path)) return NO;
#if defined(_WIN32)
	return MADWinFileIsPrivate(path);
#else
	return MADPosixFileIsPrivate(path);
#endif
}

@end
