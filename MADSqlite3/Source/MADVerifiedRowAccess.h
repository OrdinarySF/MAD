//
//  MADVerifiedRowAccess.h
//  MADSqlite3
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-internal verified-result row access (R1.0D2B).  A verified result
//  handle implements MADVerifiedRowSource; tables, enumerators and export
//  readers acquire a lease for an entry generation and create read-only SQLite
//  connections only through that lease.  Every SQLite opening reserves an
//  admission from the live owner before touching a pathname/descriptor; the
//  admission binds the exact lease, entry, adapter, URI and retained map, and
//  remains held through actual SQLite destruction (including deferred close_v2
//  with outstanding statements).
//
//  Unverified callers never create a lease and never inherit verified status.
//

#ifndef MADSqlite3_MADVerifiedRowAccess_h
#define MADSqlite3_MADVerifiedRowAccess_h

#import <Foundation/Foundation.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

NS_ASSUME_NONNULL_BEGIN

@class NSError;
@protocol MADVerifiedTableBinding;

/// Live owner reservation for one verified SQLite opening.  The owning handle
/// validates and reserves it atomically before any SQLite open call; SQLite
/// destruction (or a failed open/hand-off) releases it exactly once.
@protocol MADVerifiedConnectionAdmission <NSObject>

/// Owner-authoritative SQLite filename/URI copied at reservation time.
@property (nonatomic, readonly, copy) NSString *sqliteFilename;
/// Owner-authoritative bound URL used for identity/integrity checks.
@property (nonatomic, readonly, copy) NSURL *boundDatabaseURL;

/// Revalidates the exact owner state immediately before SQLite is touched
/// (cheap descriptor/path identity checks, cancellation, stale configuration).
- (BOOL)admissionValidateBeforeOpenWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
/// Called once after SQLite opened the connection and attached its lifetime
/// tracker.  Returns NO when the owner/lease stopped being valid while opening,
/// in which case the caller must close the SQLite handle and refuse the open.
- (BOOL)admissionDidOpen;
/// Rolls back a failed open or SQLite hand-off; idempotent.
- (void)admissionDidFail;
/// Called exactly once when SQLite actually destroys the connection (possibly
/// after a deferred close_v2); idempotent with admissionDidFail.
- (void)admissionDidDestroy;

@end

/// One-use binding owned by one MADDatabaseConnectionSqlite3 configuration.
/// Copies share the binding; only one copy can obtain an admission, and a stale
/// copy after release/close/cancellation is rejected before SQLite sees a path.
@protocol MADVerifiedConnectionBinding <NSObject>

@property (nonatomic, readonly, copy, nullable) NSString *sqliteFilename;
@property (nonatomic, readonly, copy, nullable) NSURL *boundDatabaseURL;

/// Atomically consumes this binding and asks the live owner to reserve one
/// SQLite opening for the exact entry/adapter/URI/map.  Returns nil with an
/// error for stale, copied-after-use or substituted configurations.
- (nullable id<MADVerifiedConnectionAdmission>)admitWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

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
/// which must close it; the lease remains active until every SQLite connection
/// reservation/open is actually destroyed and the consumer calls -releaseLease.
- (nullable MADDatabaseConnection *)newReadOnlyConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Reserves one admission for a new SQLite opening from this lease's live owner.
/// The supplied filename/URL must equal the owner's current verified entry,
/// adapter, URI and retained map exactly; stale or substituted values fail
/// before SQLite opens anything.
- (nullable id<MADVerifiedConnectionAdmission>)admitConnectionWithSQLiteFilename:(NSString *)sqliteFilename
																boundDatabaseURL:(NSURL *)boundDatabaseURL
																			error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Installs a block invoked when the lease becomes invalid or the handle is
/// closed/invalidated.  The block must close the enumerator's statement and
/// connection and must be thread-safe with respect to the enumerator's reads.
/// Pass nil to clear it (for example from -close).  The block is invoked
/// outside internal locks.
- (void)setCancellationHandler:(nullable void (^)(void))handler;

/// Balances the consumer's hold on the lease.  Idempotent.  The lease ends when
/// no admission/connection reservation remains (including a deferred close with
/// outstanding statements) and the consumer hold is released.
- (void)releaseLease;

@end

@protocol MADVerifiedRowSource <NSObject>

/// Acquires a new lease for `generation` within the handle's verified epoch.
/// Returns nil and fills `error` when the handle is invalid/closed, the entry is
/// unknown, revalidation fails or the handle was cancelled.  `fresh` performs a
/// fresh whole-entry content verification before granting the lease.
- (nullable id<MADVerifiedRowLease>)newLeaseForEntryGeneration:(NSString *)generation
									  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Binds a retained verified map buffer, entry generation and row URL to an
/// owner-issued table binding.  The handle accepts only its exact verified map
/// bytes and entry; unrelated map/source combinations are refused.
- (nullable id<MADVerifiedTableBinding>)verifiedTableBindingWithMapData:(NSData *)mapData
														entryGeneration:(NSString *)entryGeneration
														 rowDatabaseURL:(NSURL *)rowDatabaseURL
																	error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

@protocol MADVerifiedTableBinding <NSObject>

@property (nonatomic, readonly, copy) NSString *entryGeneration;
@property (nonatomic, readonly, copy, nullable) NSData *columnMapData;
@property (nonatomic, readonly, copy) NSURL *rowDatabaseURL;

/// Acquires a lease through the same owner/entry binding.
- (nullable id<MADVerifiedRowLease>)newLeaseWithFreshContentVerification:(BOOL)fresh
																	error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

@interface MADDatabaseConnectionSqlite3 (MADVerifiedBinding)

/// Engine-internal verified binding: the connection obtains a live admission
/// from `binding` before opening SQLite; the admission supplies the read-only
/// SQLite URI (`mode=ro&immutable=1`), keeps `boundDatabaseURL` for integrity
/// checks, holds the owner's lease through actual SQLite destruction, and never
/// registers a pathname-based active SQLite database.
- (instancetype)initWithVerifiedBinding:(id<MADVerifiedConnectionBinding>)binding;

/// Compatibility construction of a one-use binding over raw fields.  The lease
/// owner still validates exact entry/adapter/URI/map on admission; copies share
/// the one-use binding and stale/substituted configurations fail before SQLite.
- (instancetype)initWithVerifiedSQLiteFilename:(NSString *)sqliteFilename
							  boundDatabaseURL:(NSURL *)boundDatabaseURL
								 verifiedLease:(id<MADVerifiedRowLease>)lease;

@property (nonatomic, readonly, copy, nullable) NSString *verifiedSQLiteFilename;
@property (nonatomic, readonly, strong, nullable) id<MADVerifiedRowLease> verifiedLease;
@property (nonatomic, readonly, strong, nullable) id<MADVerifiedConnectionBinding> verifiedBinding;

@end

/// Test-only deterministic coordination hooks.  Production never sets these.
/// The interlock runs synchronously at named stages (`enumerator_next_locked`,
/// `enumerator_invalidation_callback`, `verified_open_after_admission`,
/// `verified_sqlite_open`) and cannot grant verification or replace result
/// bytes.  The forced-failure counter makes the next verified SQLite
/// open fail after admission reservation to exercise rollback paths; pass NO
/// to clear.  Both hooks are inert unless tests install them.
FOUNDATION_EXPORT void MADVerifiedRowAccessSetTestInterlock(void (^ _Nullable block)(NSString *stage));
FOUNDATION_EXPORT void MADVerifiedRowAccessRunTestInterlock(NSString *stage);
FOUNDATION_EXPORT void MADVerifiedRowAccessSetTestForcedVerifiedOpenFailure(BOOL fail);

NS_ASSUME_NONNULL_END

#endif
