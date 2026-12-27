//
//  MADDatabaseSqlite3ResultValueTests.m
//  MADSqlite3Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the two result-value factories on MADDatabaseSqlite3, driven against
//  a real in-memory sqlite3 database.  The untyped factory is the hot path every fast
//  table and enumerator read goes through; the cast factory is its declared-type
//  sibling.
//
//  One case is deliberately NOT exercised: the cast factory's text-family branches
//  call free() on the pointer sqlite3_column_text hands back, which belongs to the
//  statement -- calling them would corrupt the heap rather than fail a test.  See
//  docs/project/registers/BUGS.md.
//
//  MADDatabaseResultValue (MADSqlite3/Source/MADDatabaseResultValue.m) is a dead
//  near-copy of these two methods: the file is in no target's Sources phase, so the
//  class is in no binary and cannot be linked against.  Also recorded in docs/project/registers/BUGS.md.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>

#import "MADDatabaseSqlite3.h"
#import "sqlite3.h"

@interface MADDatabaseSqlite3ResultValueTests : XCTestCase

@property (nonatomic, assign) sqlite3 *database;
@property (nonatomic, assign) sqlite3_stmt *statement;

@end

@implementation MADDatabaseSqlite3ResultValueTests

- (void)setUp {
	[super setUp];
	XCTAssertEqual(sqlite3_open(":memory:", &_database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(self.database,
								"CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT);"
								"INSERT INTO t VALUES (42, 1.5, 'hello', x'0102', NULL);",
								NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT i, r, s, b, n FROM t", -1, &_statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(self.statement), SQLITE_ROW);
}

- (void)tearDown {
	sqlite3_finalize(_statement);
	_statement = NULL;
	sqlite3_close(_database);
	_database = NULL;
	[super tearDown];
}

#pragma mark - Untyped factory (the hot path)

- (void)testUntypedFactoryMapsEverySqliteColumnType {
	NSObject *integer = [MADDatabaseSqlite3 databaseResultValue:self.statement columnNumber:0];
	XCTAssertTrue([integer isKindOfClass:[NSNumber class]]);
	XCTAssertEqualObjects(integer, @42);

	NSObject *real = [MADDatabaseSqlite3 databaseResultValue:self.statement columnNumber:1];
	XCTAssertTrue([real isKindOfClass:[NSNumber class]]);
	XCTAssertEqualWithAccuracy([(NSNumber *)real doubleValue], 1.5, 0.0001);

	NSObject *text = [MADDatabaseSqlite3 databaseResultValue:self.statement columnNumber:2];
	XCTAssertTrue([text isKindOfClass:[NSString class]]);
	XCTAssertEqualObjects(text, @"hello");

	NSObject *blob = [MADDatabaseSqlite3 databaseResultValue:self.statement columnNumber:3];
	XCTAssertTrue([blob isKindOfClass:[NSData class]]);
	XCTAssertEqual(((NSData *)blob).length, (NSUInteger)2);

	NSObject *null = [MADDatabaseSqlite3 databaseResultValue:self.statement columnNumber:4];
	XCTAssertEqual(null, [NSNull null]);
}

#pragma mark - Declared-type factory, numeric and blob branches

- (void)testCastFactoryMapsTheNumericFamily {
	NSNumber *integer = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
																forColumnNumber:0
																	   withType:MADDataTypeInteger];
	XCTAssertEqualObjects(integer, @42);

	NSNumber *asLong = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
															   forColumnNumber:0
																	  withType:MADDataTypeLong];
	XCTAssertEqualObjects(asLong, @42);

	NSNumber *asShort = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
																forColumnNumber:0
																	   withType:MADDataTypeShort];
	XCTAssertEqual(asShort.intValue, 42);

	NSNumber *real = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
															 forColumnNumber:1
																	withType:MADDataTypeDouble];
	XCTAssertEqualWithAccuracy(real.doubleValue, 1.5, 0.0001);

	NSNumber *asDecimal = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
																  forColumnNumber:1
																		 withType:MADDataTypeDecimal];
	XCTAssertEqualWithAccuracy(asDecimal.doubleValue, 1.5, 0.0001);
}

- (void)testCastFactoryReadsBlobs {
	NSData *blob = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
														 forColumnNumber:3
																withType:MADDataTypeBlob];
	XCTAssertTrue([blob isKindOfClass:[NSData class]]);
	XCTAssertEqual(blob.length, (NSUInteger)2);

	NSData *asImage = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:self.statement
															forColumnNumber:3
																   withType:MADDataTypeImage];
	XCTAssertEqual(asImage.length, (NSUInteger)2);
}

- (void)testCastFactoryAnswersNullForUnknownAndNullTypes {
	NSObject *unknown = [MADDatabaseSqlite3 databaseResultValueCast:self.statement
													forColumnNumber:2
														   withType:MADDataTypeUnknown];
	XCTAssertEqual(unknown, [NSNull null]);

	NSObject *nullType = [MADDatabaseSqlite3 databaseResultValueCast:self.statement
													 forColumnNumber:4
															withType:MADDataTypeNull];
	XCTAssertEqual(nullType, [NSNull null]);
}

#pragma mark - Declared-type factory, exact decimal

- (void)testCastFactoryReadsExactDecimalTextWithoutDoubleRounding {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE d (v TEXT);"
		"INSERT INTO d VALUES ('1234567890123456789012345678.0123456789'), ('not-a-number');",
		NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT v FROM d", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	NSObject *exact = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
															  forColumnNumber:0
																	 withType:MADDataTypeDecimal];
	XCTAssertTrue([exact isKindOfClass:[NSDecimalNumber class]], @"exact decimal cast gave %@", [exact class]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)exact stringValue]),
						  @"1234567890123456789012345678.0123456789");
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	NSObject *malformed = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																   forColumnNumber:0
																		  withType:MADDataTypeDecimal];
	XCTAssertTrue([malformed isKindOfClass:[NSString class]], @"malformed decimal text must not become a number");
	XCTAssertEqualObjects(malformed, @"not-a-number");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

#pragma mark - Declared-type factory, date/time fall-through

- (void)testCastFactoryDateFamilyOnANonTextColumnAnswersNothing {
	// The date/time family falls to the default branch, which only answers when the
	// column actually holds text; on anything else the strong local stays nil.  The
	// header declares the return nonnull, so this documents the gap.
	NSObject *dateOnInteger = [MADDatabaseSqlite3 databaseResultValueCast:self.statement
														  forColumnNumber:0
																 withType:MADDataTypeDate];
	XCTAssertNil(dateOnInteger);
}


#pragma mark - Exact text and blob boundaries

- (void)testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE v (s TEXT, e BLOB, b BLOB, n TEXT);", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(database,
		"INSERT INTO v VALUES (?, ?, ?, ?);", -1, &statement, NULL), SQLITE_OK);
	const char textBytes[] = {'A', '\0', 'B'};
	XCTAssertEqual(sqlite3_bind_text(statement, 1, textBytes, 3, SQLITE_TRANSIENT), SQLITE_OK);
	XCTAssertEqual(sqlite3_bind_blob(statement, 2, "", 0, SQLITE_TRANSIENT), SQLITE_OK);
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	XCTAssertEqual(sqlite3_bind_blob(statement, 3, blobBytes, 5, SQLITE_TRANSIENT), SQLITE_OK);
	XCTAssertEqual(sqlite3_bind_text(statement, 4, "", 0, SQLITE_TRANSIENT), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE);
	sqlite3_finalize(statement);
	statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT s, e, b, n FROM v;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);

	NSString *embedded = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0];
	XCTAssertTrue([embedded isKindOfClass:[NSString class]]);
	XCTAssertEqualObjects(embedded, @"A\0B");
	XCTAssertEqual(embedded.length, (NSUInteger)3);

	NSData *empty = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	XCTAssertTrue([empty isKindOfClass:[NSData class]], @"a zero-length blob is not SQL NULL");
	XCTAssertEqual(empty.length, (NSUInteger)0);

	NSData *zeroBytes = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:2];
	XCTAssertTrue([zeroBytes isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(zeroBytes, [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)]);

	NSString *emptyText = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:3];
	XCTAssertTrue([emptyText isKindOfClass:[NSString class]]);
	XCTAssertEqualObjects(emptyText, @"");

	NSString *castText = (NSString *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																		  forColumnNumber:0
																				 withType:MADDataTypeString];
	XCTAssertEqualObjects(castText, embedded);
	NSData *castEmpty = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																		forColumnNumber:1
																			 withType:MADDataTypeBlob];
	XCTAssertTrue([castEmpty isKindOfClass:[NSData class]]);
	XCTAssertEqual(castEmpty.length, (NSUInteger)0);
	NSData *castZero = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																	 forColumnNumber:2
																		 withType:MADDataTypeBlob];
	XCTAssertEqualObjects(castZero, zeroBytes);
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

- (void)testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE v (t TEXT, b BLOB); INSERT INTO v VALUES (NULL, NULL), ('', x'');",
		NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT t, b FROM v ORDER BY rowid;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], [NSNull null]);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1], [NSNull null]);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], @"");
	NSData *emptyBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	XCTAssertTrue([emptyBlob isKindOfClass:[NSData class]]);
	XCTAssertEqual(emptyBlob.length, (NSUInteger)0);
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

- (void)testErrorAwareDecoderDistinguishesNullEmptyAndFailedConversion {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE v (t TEXT, b BLOB);"
		"INSERT INTO v VALUES (NULL, NULL), ('', x''), ('A' || char(0) || 'B', x'000100FF00'), "
		"('Ünïcode 日本語', x'0102'), (CAST(X'FF' AS TEXT), x'03');",
		NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT t, b FROM v ORDER BY rowid;", -1, &statement, NULL), SQLITE_OK);
	NSError *error = nil;

	// SQL NULL and legitimate zero-length values keep their own representations.
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], [NSNull null]);
	XCTAssertNil(error);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error], [NSNull null]);
	XCTAssertNil(error);

	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], @"");
	XCTAssertNil(error);
	NSData *emptyBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	XCTAssertTrue([emptyBlob isKindOfClass:[NSData class]]);
	XCTAssertEqual(emptyBlob.length, (NSUInteger)0);
	XCTAssertNil(error);

	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	NSString *embedded = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error];
	XCTAssertEqualObjects(embedded, @"A\0B");
	XCTAssertEqual(embedded.length, (NSUInteger)3);
	NSData *blob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	XCTAssertEqualObjects(blob, [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)]);
	XCTAssertNil(error);

	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqualObjects([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], @"Ünïcode 日本語");
	XCTAssertNil(error);

	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	error = nil;
	id invalidText = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error];
	XCTAssertNil(invalidText);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	error = nil;
	id validBlobOnSameRow = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	XCTAssertEqualObjects(validBlobOnSameRow, [NSData dataWithBytes:"\x03" length:1]);
	XCTAssertNil(error);

	sqlite3_finalize(statement);
	sqlite3_close(database);
}


- (void)testErrorAwareDecoderRefusesStorageClassContradictingLogicalType {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	NSError *error = nil;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE v (d TEXT, n NUMERIC, i INTEGER, t TEXT, b BLOB, r REAL, dn REAL, di INTEGER, db BLOB, legacy NUMERIC);"
		"INSERT INTO v VALUES ('1250.00', 5, 42, 'Café', x'0102', 1.5, 1767225600.0, 1767225600, x'01', 1250.5);"
		"INSERT INTO v VALUES (NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);",
		NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT d, n, i, t, b, r, dn, di, db, legacy FROM v ORDER BY rowid;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);

	// Canonical and historical representations that agree with the logical type.
	NSArray *accepted = @[
		@[@"decimal text", @0, @(MADDataTypeDecimal)],
		@[@"number integer", @1, @(MADDataTypeNumber)],
		@[@"integer cell", @2, @(MADDataTypeInteger)],
		@[@"string text", @3, @(MADDataTypeString)],
		@[@"blob cell", @4, @(MADDataTypeBlob)],
		@[@"real cell", @5, @(MADDataTypeDouble)],
		@[@"date epoch real", @6, @(MADDataTypeDate)],
		@[@"date epoch integer", @7, @(MADDataTypeDate)],
		@[@"legacy numeric decimal", @9, @(MADDataTypeDecimal)],
	];
	for (NSArray *entry in accepted) {
		NSString *label = entry[0];
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: [entry[1] intValue]
												  dataType: (MADDataType)[entry[2] intValue]
													 error: &error];
		XCTAssertNotNil(value, @"%@", label); XCTAssertNil(error, @"%@", label);
	}

	// A storage class that contradicts the logical column type is refused.
	NSArray *refused = @[
		@[@"decimal cell as integer", @0, @(MADDataTypeInteger)],
		@[@"text cell as blob", @3, @(MADDataTypeBlob)],
		@[@"blob cell as decimal", @4, @(MADDataTypeDecimal)],
		@[@"blob cell as date", @8, @(MADDataTypeDate)],
		@[@"real cell as integer", @5, @(MADDataTypeInteger)],
	];
	for (NSArray *entry in refused) {
		NSString *label = entry[0];
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: [entry[1] intValue]
												  dataType: (MADDataType)[entry[2] intValue]
													 error: &error];
		XCTAssertNil(value, @"%@", label); XCTAssertNotNil(error, @"%@", label);
		XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain, @"%@", label); XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable, @"%@", label);
	}

	// SQL NULL is valid for every logical type.
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	for (NSNumber *type in @[@(MADDataTypeDecimal), @(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeBlob), @(MADDataTypeDate)]) {
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: 4
												  dataType: (MADDataType)type.intValue
													 error: &error];
		XCTAssertEqualObjects(value, [NSNull null], @"type %@", type); XCTAssertNil(error, @"type %@", type);
	}
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

- (void)testVerifyResultTableSchemaChecksIdentityColumnsOrderAndDeclaredTypes {
	sqlite3 *database = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE t42 (\"c1\" TEXT, \"c2\" INTEGER, \"c3\" TEXT MAD_DECIMAL, \"c4\" NUMERIC, \"c5\" NONE);"
		"CREATE TABLE hist (\"a\" NUMERIC, \"b\" TEXT, \"c\" TEXT MAD_DECIMAL);"
		"CREATE TABLE realcols (\"f\" REAL, \"d\" REAL);"
		"CREATE VIEW tview AS SELECT c1, c2 FROM t42;",
		NULL, NULL, NULL), SQLITE_OK);
	NSArray *names = @[@"c1", @"c2", @"c3", @"c4", @"c5"];
	NSArray *types = @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)];
	NSError *error = nil;
	BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"t42"
											  columnNames:names logicalColumnTypes:types error:&error];
	XCTAssertTrue(ok, @"%@", error); XCTAssertNil(error);

	// Historical Decimal and floating declarations remain accepted.
	error = nil;
	ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"hist"
										 columnNames:@[@"a", @"b", @"c"]
								  logicalColumnTypes:@[@(MADDataTypeDecimal), @(MADDataTypeDecimal), @(MADDataTypeDecimal)]
											  error:&error];
	XCTAssertTrue(ok, @"%@", error); XCTAssertNil(error);
	error = nil;
	ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"realcols"
										 columnNames:@[@"f", @"d"]
								  logicalColumnTypes:@[@(MADDataTypeFloat), @(MADDataTypeDouble)]
											  error:&error];
	XCTAssertTrue(ok, @"%@", error); XCTAssertNil(error);

	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; NSInteger code; NSString *reason; } bad[] = {
		{@"missing table", @"absent", names, types, MADDatabaseSqlite3ErrorExecuteFailed, @"no such table: absent"},
		{@"missing column", @"t42", @[@"c1", @"c2", @"c3", @"c4"], @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal), @(MADDataTypeNumber)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"columns"},
		{@"unexpected column", @"t42", @[@"c1", @"c2", @"c3", @"c4", @"c5", @"c6"], [types arrayByAddingObject:@(MADDataTypeString)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"columns"},
		{@"wrong order", @"t42", @[@"c2", @"c1", @"c3", @"c4", @"c5"], @[@(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"column 1"},
		{@"declared type contradiction", @"t42", names, @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"requires TEXT"},
		{@"view instead of table", @"tview", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"not an ordinary table"},
		{@"mismatched logical list", @"t42", names, @[@(MADDataTypeString)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"type list disagree"},
	};
	for (size_t index = 0; index < sizeof(bad) / sizeof(bad[0]); index++) {
		error = nil;
		ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:bad[index].table
											 columnNames:bad[index].names logicalColumnTypes:bad[index].types error:&error];
		XCTAssertFalse(ok, @"%@", bad[index].label);
		XCTAssertNotNil(error, @"%@", bad[index].label);
		XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain, @"%@", bad[index].label);
		XCTAssertEqual(error.code, bad[index].code, @"%@", bad[index].label);
		NSString *reason = error.userInfo[NSLocalizedFailureReasonErrorKey] ?: error.localizedDescription ?: @"";
		XCTAssertTrue([reason rangeOfString:bad[index].reason].location != NSNotFound, @"%@: %@", bad[index].label, reason);
	}
	sqlite3_close(database);
}


- (void)testVerifyResultTableSchemaRefusesNonRowidGeneratedAndHiddenPhysicalSchemas {
	sqlite3 *database = NULL;
	XCTAssertEqual(sqlite3_open(":memory:", &database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database,
		"CREATE TABLE ordinary_pk (\"c1\" INTEGER PRIMARY KEY, \"c2\" TEXT, \"c3\" TEXT);"
		"CREATE TABLE ordinary_str (\"c1\" TEXT, \"c2\" INTEGER, \"c3\" NUMERIC);"
		"CREATE TABLE strict_t (\"c1\" TEXT, \"c2\" INTEGER) STRICT;"
		"CREATE TABLE zero_hist (\"c1\" TEXT, \"c2\" TEXT);"
		"CREATE TABLE wr (\"c1\" TEXT PRIMARY KEY, \"c2\" INTEGER) WITHOUT ROWID;"
		"CREATE TABLE gen_v (\"c1\" TEXT, \"c2\" TEXT, \"g\" INTEGER GENERATED ALWAYS AS (1) VIRTUAL);"
		"CREATE TABLE gen_s (\"c1\" TEXT, \"c2\" TEXT, \"g\" INTEGER GENERATED ALWAYS AS (1) STORED);"
		"CREATE TABLE gen_rowid (\"c1\" TEXT, \"c2\" TEXT, \"rowid\" INTEGER GENERATED ALWAYS AS (1) VIRTUAL);"
		"CREATE TABLE col_rowid (\"c1\" TEXT, \"c2\" TEXT, \"rowid\" TEXT);"
		"CREATE TABLE alias_upper (\"c1\" TEXT, \"c2\" TEXT, \"ROWID\" TEXT);"
		"CREATE TABLE alias_mixed (\"c1\" TEXT, \"c2\" TEXT, \"RoWiD\" TEXT);"
		"CREATE TABLE alias_under (\"c1\" TEXT, \"c2\" TEXT, \"_rowid_\" TEXT);"
		"CREATE TABLE alias_oid (\"c1\" TEXT, \"c2\" TEXT, \"oid\" TEXT);"
		"CREATE VIRTUAL TABLE fts_v USING fts5(c1, c2);",
		NULL, NULL, NULL), SQLITE_OK);

	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; } accepted[] = {
		{@"ordinary integer primary key", @"ordinary_pk", @[@"c1", @"c2", @"c3"], @[@(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeString)]},
		{@"ordinary table with historical decimal", @"ordinary_str", @[@"c1", @"c2", @"c3"], @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal)]},
		{@"strict ordinary rowid table", @"strict_t", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)]},
		{@"zero-row historical table", @"zero_hist", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeDecimal)]},
	};
	for (size_t index = 0; index < sizeof(accepted) / sizeof(accepted[0]); index++) {
		NSError *error = nil;
		BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:accepted[index].table
												  columnNames:accepted[index].names logicalColumnTypes:accepted[index].types error:&error];
		XCTAssertTrue(ok, @"%@: %@", accepted[index].label, error);
		XCTAssertNil(error, @"%@", accepted[index].label);
	}

	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; NSString *reason; } refused[] = {
		{@"WITHOUT ROWID", @"wr", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)], @"WITHOUT ROWID"},
		{@"generated virtual extra", @"gen_v", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated virtual"},
		{@"generated stored extra", @"gen_s", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated stored"},
		{@"generated rowid", @"gen_rowid", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated"},
		{@"explicit rowid", @"col_rowid", @[@"c1", @"c2", @"rowid"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit ROWID", @"alias_upper", @[@"c1", @"c2", @"ROWID"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit RoWiD", @"alias_mixed", @[@"c1", @"c2", @"RoWiD"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit _rowid_", @"alias_under", @[@"c1", @"c2", @"_rowid_"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit oid", @"alias_oid", @[@"c1", @"c2", @"oid"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"virtual FTS5 table", @"fts_v", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"virtual tables are not supported"},
		{@"virtual table shadow", @"fts_v_data", @[], @[], @"shadow tables are not supported"},
	};
	for (size_t index = 0; index < sizeof(refused) / sizeof(refused[0]); index++) {
		NSError *error = nil;
		BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:refused[index].table
												  columnNames:refused[index].names logicalColumnTypes:refused[index].types error:&error];
		XCTAssertFalse(ok, @"%@", refused[index].label);
		XCTAssertNotNil(error, @"%@", refused[index].label);
		XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain, @"%@", refused[index].label);
		XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorRowSchemaMismatch, @"%@", refused[index].label);
		NSString *reason = error.userInfo[NSLocalizedFailureReasonErrorKey] ?: error.localizedDescription ?: @"";
		XCTAssertTrue([reason rangeOfString: refused[index].reason].location != NSNotFound,
			@"%@: %@", refused[index].label, reason);
	}
	sqlite3_close(database);
}

@end
