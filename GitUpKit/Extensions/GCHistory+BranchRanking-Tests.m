//  Copyright (C) 2015-2019 Pierre-Olivier Latour <info@pol-online.net>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <http://www.gnu.org/licenses/>.

#if !__has_feature(objc_arc)
#error This file requires ARC
#endif

#import "GCTestCase.h"
#import "GCRepository+Mock.h"
#import <GitUpKit/GCHistory+BranchRanking.h>

// Mock commits are created one second apart unless they have a date, so only the topology matters in most of these tests
@implementation GCEmptyRepositoryTests (GCHistory_BranchRanking)

- (NSArray<GCHistoryBranchRank*>*)_rankBranchesFromNotation:(NSString*)notation {
  XCTAssertNotNil([self.repository createMockCommitHierarchyFromNotation:notation force:NO error:NULL]);
  GCHistory* history = [self.repository loadHistoryUsingSorting:kGCHistorySorting_None error:NULL];
  XCTAssertNotNil(history);
  return [history rankBranches];
}

- (void)testBranchRanking_Empty {
  GCHistory* history = [self.repository loadHistoryUsingSorting:kGCHistorySorting_None error:NULL];
  XCTAssertEqualObjects([history rankBranches], @[]);
}

- (void)testBranchRanking_Fork {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"\
m0 - m1 - m2 - m3 - m4<master> \n\
t0(m1) - t1<topic>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"topic" ]));
  XCTAssertEqualWithAccuracy(ranks[0].persistence, 1.0, 0.001);
  XCTAssertLessThan(ranks[1].persistence, ranks[0].persistence);
  XCTAssertLessThan(ranks[1].score, ranks[0].score);
}

// A branch tip on top of another one must not take over the commits below
- (void)testBranchRanking_Stacked {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"m0 - m1 - m2<master> - m3<topic>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"topic" ]));
  XCTAssertLessThan(ranks[1].persistence, ranks[0].persistence);
}

- (void)testBranchRanking_Merged {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"\
m0 - m1 - m2 \n\
t0(m1) - t1<topic> \n\
m3(m2,t1) - m4<master>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"topic" ]));
  XCTAssertLessThan(ranks[1].persistence, ranks[0].persistence);
}

// Branches with the same name are ranked together, whichever is ahead
- (void)testBranchRanking_Remote {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"\
m0 - m1 - m2 - m3 - m4<master> - m5 - m6[origin/master] \n\
t0(m1) - t1<topic>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"origin/master", @"topic" ]));
  XCTAssertEqual(ranks[0].persistence, ranks[1].persistence);
  XCTAssertLessThan(ranks[2].persistence, ranks[1].persistence);
}

- (void)testBranchRanking_LongLived {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"\
m0 - m1 - m2 - m3 - m4 - m5 - m6 - m7 - m8 - m9<master> \n\
d0(m1) - d1 - d2 - d3 - d4 - d5(d4,m5)<develop> \n\
t0(m8)<topic>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"develop", @"topic" ]));
  XCTAssertLessThan(ranks[1].persistence, ranks[0].persistence);
  XCTAssertLessThan(ranks[2].persistence, ranks[1].persistence);
}

// A branch tip on top of another one only takes over the commits below after enough weeks of activity
- (void)testBranchRanking_Takeover_NotEnough {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"m0 - m1@70 - m2@140<stable> - m3@147 - m4@154 - m5@161<next>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"stable", @"next" ]));
  XCTAssertEqualWithAccuracy(ranks[0].persistence, 1.0, 0.001);
  XCTAssertGreaterThan(ranks[1].persistence, 0.0);
}

- (void)testBranchRanking_Takeover_Enough {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"n0 - n1@70 - n2@140<old> - n3@147 - n4@154 - n5@161 - n6@168<main>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"main", @"old" ]));
  XCTAssertEqualWithAccuracy(ranks[0].persistence, 1.0, 0.001);
  XCTAssertEqual(ranks[1].persistence, 0.0);
}

// Among branches with the same persistence, the one with the most recent tip comes first
- (void)testBranchRanking_Recency {
  NSInteger today = floor([NSDate timeIntervalSinceReferenceDate] / (24.0 * 3600.0));
  NSString* notation = [NSString stringWithFormat:@"\
m0 - m1 - m2 - m3@%li<master> \n\
a0(m1)@%li<alpha> \n\
b0(m1)@%li<beta>",
                                                  (long)(today - 90), (long)(today - 60), (long)(today - 2)];
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:notation];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"master", @"beta", @"alpha" ]));
  XCTAssertEqual(ranks[1].persistence, ranks[2].persistence);
  XCTAssertGreaterThan(ranks[1].recency, 0.9);
  XCTAssertEqualWithAccuracy(ranks[2].recency, 0.25, 0.01);
  XCTAssertGreaterThan(ranks[1].score, ranks[2].score);
  XCTAssertGreaterThan(ranks[0].score, ranks[1].score);
}

// A branch must not be ranked together with the one whose full name is its short name
- (void)testBranchRanking_FullName {
  NSArray<GCHistoryBranchRank*>* ranks = [self _rankBranchesFromNotation:@"\
m0 - m1 - m2 - m3 - m4<main> \n\
t0(m1)<refs/heads/main>"];
  XCTAssertEqualObjects([ranks valueForKeyPath:@"branch.name"], (@[ @"main", @"refs/heads/main" ]));
  XCTAssertLessThan(ranks[1].persistence, ranks[0].persistence);
}

@end
