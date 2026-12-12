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

#import <GitUpKit/GCCore.h>

@interface GCHistoryBranchRank : NSObject
@property(nonatomic, readonly) GCBranch* branch;  // GCHistoryLocalBranch or GCHistoryRemoteBranch
@property(nonatomic, readonly) double persistence;  // From 0 (short-lived topic branch) to 1 (trunk)
@property(nonatomic, readonly) double recency;  // From 0 (old tip) to 1 (tip committed just now)
@property(nonatomic, readonly) double score;  // From 0 to 1 - Mix of persistence and recency where persistence dominates
@end

@interface GCHistory (BranchRanking)
- (NSArray<GCHistoryBranchRank*>*)rankBranches;  // All local and remote branches sorted by descending score - Scoring is linear in the number of commits and branches
@end
