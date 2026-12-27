//
//  MADPrivateStorage.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Owner-private storage for MAD-managed published results and their
//  associated sensitive artifacts (BUG-083).  This is filesystem privacy for
//  the current OS user only; it is not execution-context binding and does not
//  implement authorization between database accounts, profiles or sessions.
//
//  Contract
//  --------
//  - POSIX/Apple managed directories are owner-only (mode 0700, no effective
//    allow ACL for another principal); managed files are owner-only (mode
//    0600 in effect).  Creation establishes the restriction at creation and
//    validates inherited ACLs before any sensitive content is written.
//    Windows uses a protected DACL granting only the current user, SYSTEM and
//    Administrators (owners of the file), on volumes with persistent ACLs;
//    network/UNC/mapped and non-ACL filesystems are refused.  Privileged
//    administrators/SYSTEM are trusted by the platform and are not isolated
//    from by this contract.
//  - Managed result directories must lie below a supported MAD-managed root
//    (the per-user cache directory, the temporary directory or an Apple
//    application-group container); arbitrary home/document/export/system
//    paths are refused without modification.  An existing managed leaf
//    directory that is not private may be tightened in place only when it is
//    a real directory owned by the current user with a recognizably
//    MAD-managed name (numeric namespace/handle, `Cache`, `mac-designer`,
//    a `mad-*` workspace, or a UUID temporary workspace; new names may be
//    created under supported roots).
//    Tightening removes group/other access only; it never adds owner
//    permissions or grants.  For a repaired directory, direct recognisable
//    MAD result artifacts (and the `mac-designer` cache subdirectory) are
//    tightened one level; unrelated files and directories are preserved
//    untouched.  There is no recursive migration and no automatic deletion or
//    rewriting of result content.
//  - Symbolic links, reparse points, unexpected file types, ownership
//    mismatches and unsupported/remote locations are refused with a
//    structured error; no link target is followed or modified.
//  - Apple application-group cache namespaces remain reachable by sandboxed
//    apps in the same group (iOS apps share the `mobile` POSIX user); sandbox
//    and file-protection semantics are preserved.
//  - `error` may be NULL.  Errors use MADPrivateStorageErrorDomain and carry
//    a recovery-oriented localized description; they never include result
//    row data, credentials or parameter values.
//

#ifndef MAD_MADPrivateStorage_h
#define MAD_MADPrivateStorage_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADPrivateStorageErrorDomain;

typedef NS_ENUM(NSInteger, MADPrivateStorageErrorCode) {
	MADPrivateStorageErrorInvalidPath = 1,
	MADPrivateStorageErrorNotDirectory,
	MADPrivateStorageErrorUnexpectedFileType,
	MADPrivateStorageErrorSymbolicLink,
	MADPrivateStorageErrorOwnershipMismatch,
	MADPrivateStorageErrorUnsupportedLocation,
	MADPrivateStorageErrorInsecurePermissions,
	MADPrivateStorageErrorIO,
};

@interface MADPrivateStorage : NSObject

/// Prepares a MAD-managed result directory for use.
///
/// A missing leaf is created owner-private when `createIfMissing` is YES; when
/// it is NO an absent directory is not an error and nothing is created.  An
/// existing leaf must be a current-user-owned real directory.  If it is not
/// already owner-private, only that leaf is tightened (and, once, recognised
/// direct MAD artifacts inside it), never an independently owned container.
/// Returns NO with an error when privacy cannot be established safely;
/// existing files and directories are preserved.
+ (BOOL)prepareManagedDirectoryAtURL:(NSURL *)directoryURL
					 createIfMissing:(BOOL)createIfMissing
							   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Prepares a MAD-managed result file (row database, retained column map,
/// receipt, telemetry, marker, layout store).  A missing file is created
/// empty with owner-private permissions when `createIfMissing` is YES, before
/// SQLite or Foundation writes through it.  An existing path must be a
/// regular current-user-owned file; if it has group/other access, only that
/// file is tightened.  Links, reparse points, directories and devices are
/// refused.  This does not create the parent directory.
+ (BOOL)prepareManagedFileAtURL:(NSURL *)fileURL
				createIfMissing:(BOOL)createIfMissing
						  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically replaces `fileURL` with `data` using an owner-private sibling
/// temporary file created with its final permissions.  The destination must
/// be absent or a regular current-user-owned file; links, reparse points and
/// unrelated file types are refused and left untouched.  The caller owns
/// durability flushing where the publication contract requires it.
+ (BOOL)writePrivateData:(NSData *)data
				   toURL:(NSURL *)fileURL
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically copies a regular current-user-owned file to `destinationURL`
/// with streaming I/O through an owner-private sibling temporary file, so
/// large row databases are never loaded into memory and never exist with
/// permissive permissions.  The destination must be absent or a regular
/// current-user-owned file; links/reparse points/unexpected types are refused.
+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Same as +copyPrivateFileAtURL:toURL:error:, flushing the private temporary
/// file before the atomic rename when `durable` is YES (callers that own a
/// publication durability ordering use this).
+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					 durable:(BOOL)durable
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Read-only diagnostics (create nothing, repair nothing): YES only for an
/// existing current-user-owned real directory with no effective group/other
/// access under the same rules used by +prepareManagedDirectoryAtURL:....
+ (BOOL)managedDirectoryIsPrivateAtURL:(NSURL *)directoryURL;

/// Read-only diagnostics (create nothing, repair nothing): YES only for an
/// existing current-user-owned regular file with no group/other access, no
/// link/reparse point and no unsupported ACL.
+ (BOOL)managedFileIsPrivateAtURL:(NSURL *)fileURL;

@end

NS_ASSUME_NONNULL_END

#endif
