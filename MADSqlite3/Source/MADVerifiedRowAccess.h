//
//  MADVerifiedRowAccess.h
//  MADSqlite3
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-internal verified-result row access (R1.0D2B).  A verified result
//  handle implements MADVerifiedRowSource; tables, enumerators and export
//  readers acquire a lease for an entry generation and create read-only SQLite
//  connections only through that lease.  The lease is bound to the engine's
//  verified bytes (descriptor-bound POSIX connection or owner-private verified
//  snapshot), revalidates identity/epoch at operation boundaries and cancels
//  dependent enumerators/connections before the handle releases pins.
//
//  Unverified callers never create a lease and never inherit verified status.
//

#ifndef MADSqlite3_MADVerifiedRowAccess_h
#define MADSqlite3_MADVerifiedRowAccess_h

#import <Foundation/Foundation.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

NS_ASSUME_NONNULL_BEGIN

@class NSError;

@protocol MADVerifiedRowLease <NSObject>

/// NO once the lease was invalidated, cancelled, released or its handle closed.
@property (nonatomic, readonly) BOOL isValid;
/// The failure that invalidated the lease, or nil when released normally.
@property (nonatomic, readonly, copy, nullable) NSError *failureError;

/// Revalidates the handle epoch and the entry's file identity.  When `fresh` is
/// YES, streams and checks the entry's whole-file digest and length again over
/// the verified bytes; otherwise checks identity metadata and sidecar state.
/// May invalidate the lease and all sibling leases on failure.
- (BOOL)revalidateWithFreshContentVerification:(BOOL)fresh
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a new read-only SQLite connection bound to the verified bytes for
/// this lease's entry.  Ownership of the connection transfers to the caller,
/// which must close it; the lease remains active until the SQLite connection is
/// actually destroyed and the consumer calls -releaseLease.
- (nullable MADDatabaseConnection *)newReadOnlyConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Installs a block invoked when the lease becomes invalid or the handle is
/// closed/invalidated.  The block must close the enumerator's statement and
/// connection and must be thread-safe with respect to the enumerator's reads.
/// Pass nil to clear it (for example from -close).  The block is invoked
/// outside internal locks.
- (void)setCancellationHandler:(nullable void (^)(void))handler;

/// Balances the consumer's hold on the lease.  Idempotent.  The lease ends when
/// no bound SQLite connection remains (including a deferred close with
/// outstanding statements) and the consumer hold is released.
- (void)releaseLease;

/// Called by MADDatabaseSqlite3 once the verified SQLite connection actually
/// opened; and exactly once when that SQLite connection is actually destroyed
/// (including a deferred close_v2 after outstanding statements are finalized).
- (void)verifiedConnectionDidOpen;
- (void)verifiedConnectionDidClose;

@end

@protocol MADVerifiedRowSource <NSObject>

/// Acquires a new lease for `generation` within the handle's verified epoch.
/// Returns nil and fills `error` when the handle is invalid/closed, the entry is
/// unknown, revalidation fails or the handle was cancelled.  `fresh` performs a
/// fresh whole-entry content verification before granting the lease.
- (nullable id<MADVerifiedRowLease>)newLeaseForEntryGeneration:(NSString *)generation
									  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

@interface MADDatabaseConnectionSqlite3 (MADVerifiedBinding)

/// Engine-internal verified binding: the connection opens `sqliteFilename` as a
/// read-only SQLite URI (`mode=ro&immutable=1`) instead of `databaseUrl.path`,
/// keeps `boundDatabaseURL` as its databaseUrl for fstat/integrity checks,
/// reports its SQLite lifetime to `lease`, and never registers a pathname-based
/// active SQLite database (the owning handle holds a MADPrivateStorage
/// verified-reader claim for the same bytes instead).
- (instancetype)initWithVerifiedSQLiteFilename:(NSString *)sqliteFilename
							  boundDatabaseURL:(NSURL *)boundDatabaseURL
								 verifiedLease:(id<MADVerifiedRowLease>)lease;

@property (nonatomic, readonly, copy, nullable) NSString *verifiedSQLiteFilename;
@property (nonatomic, readonly, strong, nullable) id<MADVerifiedRowLease> verifiedLease;

@end

NS_ASSUME_NONNULL_END

#endif
