//
//  MADDataTableObjectEnumerator.h
//  MAD
//
//  Created by Michael Thomason on 4/21/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADSqlite3_MADDataTableObjectEnumerator_h
#define MADSqlite3_MADDataTableObjectEnumerator_h

#import <Foundation/NSEnumerator.h>

@class MADDatabaseConnection, MADQuery, MADDataColumn, NSError;
@protocol MADVerifiedRowLease;

NS_ASSUME_NONNULL_BEGIN

@interface MADDataTableObjectEnumerator : NSEnumerator

/// Opens the query and prepares it.  Returns nil and fills `error` when the
/// statement cannot be prepared if `error` is non-NULL.  When `error` is NULL,
/// returns an empty enumerator carrying the preparation failure in its `error`
/// property instead of discarding it.
- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query
											  error:(NSError * _Nullable __autoreleasing *)error;

/// The same, retaining any preparation failure on the returned empty enumerator
/// rather than discarding it as nil.
- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											 query:(MADQuery *)query;

/// Returns an empty enumerator that opens no database and carries `failure` in
/// its `error` property.  Used when the owning table has a recorded storage
/// failure and must not reopen a prior cache URL.
- (instancetype)initWithError:(NSError *)failure;

/// Engine-internal verified-result initializer (R1.0D2B): acquires the
/// read-only connection from `lease` (bound to verified bytes) instead of a
/// pathname, and closes/releases the lease when enumeration ends, fails, is
/// cancelled or is invalidated.
- (nullable instancetype)initWithVerifiedLease:(id<MADVerifiedRowLease>)lease
									   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
									columnKeys:(NSArray <NSString *> *)columnKeys
										 query:(MADQuery *)query
										 error:(NSError * _Nullable __autoreleasing *)error;

/// The open, integrity, preparation, step or conversion failure that stopped
/// enumeration, or nil at the normal end.  A reported failure is retained across
/// later reads, fast enumeration and `close`; it is never replaced by a duplicate
/// finalization message.  Normal exhaustion and early termination are not errors.
@property (nonatomic, readonly, copy, nullable) NSError *error;

/// Finalizes the statement and closes the read connection.  Idempotent.  A
/// finalization failure is recorded only when no earlier error was reported.
- (void)close;

@end

NS_ASSUME_NONNULL_END

#endif
