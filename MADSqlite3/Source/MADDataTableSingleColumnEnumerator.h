//
//  MADDataTableSingleColumnEnumerator.h
//  MADSqlite3
//
//  Created by Michael on 5/9/25.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADSqlite3_MADDataTableSingleColumnEnumerator_h
#define MADSqlite3_MADDataTableSingleColumnEnumerator_h

#import <Foundation/NSEnumerator.h>
#import <Foundation/NSObject.h>

@class MADDatabaseConnection, MADQuery, MADDataColumn, NSError;

NS_ASSUME_NONNULL_BEGIN

@interface MADDataTableSingleColumnEnumerator : NSEnumerator<__kindof NSObject <NSCopying, NSSecureCoding> *>

- (instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
								   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
								columnKeys:(NSArray <NSString *> *)columnKeys
									 query:(MADQuery *)query;

/// The open, integrity, prepare, step or conversion failure that stopped
/// enumeration, or nil at the normal end.  A reported failure is retained across
/// later reads, fast enumeration and finalization; normal exhaustion and early
/// termination are not errors.
@property (nonatomic, readonly, copy, nullable) NSError *error;

@end

NS_ASSUME_NONNULL_END

#endif
