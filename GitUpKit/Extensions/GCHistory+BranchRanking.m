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

#import <GitUpKit/GCHistory+BranchRanking.h>

#import "GCPrivate.h"

/*
 Branches are ranked by looking at the forest formed by the first parent of every commit:

 - Wherever several lines of commits fork from the same commit, the line that continues the one below is the "heavy" one
   i.e. the one with the most commits descending from it through first parents: this is where the other lines were forked
   from and merged into, even if they have been deleted since. The other lines originate from it.
 - A line belongs to one of the branches having their tip on it, called its anchor: the default branch of a remote if any,
   or the branch that exists under the same name in most places (locally and on remotes). If this is not enough to decide,
   the lowest one is preferred unless the line goes on for long above it, as fresh branches sitting on top of the branch
   they were created from are much more common than old ones left behind it.
 - The anchor owns the line from its tip down to where the line originates. Branches above it only own the commits down to
   the next branch tip below, and branches below it do not own anything as they are entirely merged.

 The persistence of a branch then grows with the number of weeks with activity and the number of commits it owns, with the
 number of merges and forks along them, and with how far back in the history of the repository its line starts if it does
 not originate from another line. This puts the trunk first, then long-lived branches, then topic branches.

 Everything is computed in a constant number of passes over the commits using prefix sums along the first parents.
*/

#define kNone UINT32_MAX

#define kWeekInterval (7.0 * 24.0 * 3600.0)
#define kRecencyHalfLife (30.0 * 24.0 * 3600.0)
#define kRecencyWeight 0.25  // Relative to persistence
#define kIntegrationHalfSaturation 5.0  // Number of merges and forks for which a line is half-way to be considered an integration line
#define kDefaultBranchEvidence 1000000  // More than any number of branches with the same name
#define kTakeoverMinWeeks 4  // Activity above an anchor for the line to belong to a higher branch with the same evidence
#define kTakeoverMinWeeksRatio 0.05  // Relative to the activity below the anchor
#define kTakeoverMinIntegrations 5

typedef struct {
  double time;
  uint32_t parent;  // First parent
  uint32_t children;  // Number of commits having this one as first parent
  uint32_t pending;  // Number of such children not sorted yet
  uint32_t size;  // Number of commits descending from this one through first parents (including itself)
  uint32_t heavy;  // Child continuing the line among the ones leading to a branch tip
  uint32_t base;  // Bottom commit of the line
  uint32_t lower;  // Closest commit below on the line that is a branch tip
  uint32_t anchor;  // Tip of the branch owning the line (only set on the bottom commit of the line)
  uint32_t depth;  // Prefix sums from the root along first parents
  uint32_t weeks;
  uint32_t integrations;
  uint32_t tip;  // Index of the branch tip
  BOOL merge;
  BOOL live;  // Leads to a branch tip
  BOOL preferred;  // Leads to the tip of a default branch
} Node;

typedef struct {
  double commits;
  double weeks;
  double integrations;  // Merges and forks
  double root;  // From 0 to 1 depending on the age of the root commit if the line reaches one
} Stats;

@interface GCHistoryBranchRank ()
@property(nonatomic, strong) GCBranch* branch;
@property(nonatomic) double persistence;
@property(nonatomic) double recency;
@property(nonatomic) double score;
@property(nonatomic) NSUInteger groupSize;
@property(nonatomic, strong) NSString* groupName;
@end

@implementation GCHistoryBranchRank

- (NSString*)description {
  return [NSString stringWithFormat:@"%@ = %.3f (persistence = %.3f, recency = %.3f)", _branch.name, _score, _persistence, _recency];
}

@end

static inline BOOL _IsHeavier(const Node* nodes, uint32_t child, uint32_t other) {
  if (nodes[child].preferred != nodes[other].preferred) {
    return nodes[child].preferred;
  }
  if (nodes[child].size != nodes[other].size) {
    return nodes[child].size > nodes[other].size;
  }
  if (nodes[child].time < nodes[other].time) {
    return YES;
  }
  if (nodes[child].time > nodes[other].time) {
    return NO;
  }
  return child < other;
}

static inline uint32_t _FindGroup(uint32_t* groups, uint32_t index) {
  while (groups[index] != index) {
    groups[index] = groups[groups[index]];
    index = groups[index];
  }
  return index;
}

// Returns the full names of the branches the HEAD of remotes point to
static NSSet* _CopyDefaultBranchNames(GCRepository* repository, NSArray* remoteBranches) {
  NSMutableSet* names = [[NSMutableSet alloc] init];
  NSMutableSet* remoteNames = [[NSMutableSet alloc] init];
  for (GCRemoteBranch* branch in remoteBranches) {
    NSString* remoteName = branch.remoteName;
    if (remoteName && ![remoteNames containsObject:remoteName]) {
      [remoteNames addObject:remoteName];
      git_reference* reference;
      if (git_reference_lookup(&reference, repository.private, [NSString stringWithFormat:@"refs/remotes/%@/HEAD", remoteName].fileSystemRepresentation) == GIT_OK) {
        if (git_reference_type(reference) == GIT_REF_SYMBOLIC) {
          [names addObject:[NSString stringWithUTF8String:git_reference_symbolic_target(reference)]];
        }
        git_reference_free(reference);
      }
    }
  }
  return names;
}

@implementation GCHistory (BranchRanking)

- (NSArray<GCHistoryBranchRank*>*)rankBranches {
  NSArray* branches = [self.localBranches arrayByAddingObjectsFromArray:self.remoteBranches];
  uint32_t branchCount = (uint32_t)branches.count;
  if (branchCount == 0) {
    return @[];
  }
  NSUInteger localCount = self.localBranches.count;
  NSArray* commits = self.allCommits;
  uint32_t commitCount = (uint32_t)commits.count;
  uint32_t nodeCount = (uint32_t)self.nextAutoIncrementID;
  Node* nodes = (Node*)calloc(nodeCount, sizeof(Node));
  uint32_t* order = (uint32_t*)malloc(commitCount * sizeof(uint32_t));
  uint32_t* branchNodes = (uint32_t*)malloc(branchCount * sizeof(uint32_t));  // Tip commits
  uint32_t* groups = (uint32_t*)malloc(branchCount * sizeof(uint32_t));
  uint32_t* groupSizes = (uint32_t*)calloc(branchCount, sizeof(uint32_t));
  uint32_t* groupEvidences = (uint32_t*)calloc(branchCount, sizeof(uint32_t));
  double* groupPersistences = (double*)calloc(branchCount, sizeof(double));
  double* groupTimes = (double*)malloc(branchCount * sizeof(double));

  // Load commits
  double minTime = INFINITY;
  double maxTime = -INFINITY;
  for (uint32_t i = 0; i < nodeCount; ++i) {
    nodes[i].parent = kNone;
    nodes[i].heavy = kNone;
    nodes[i].anchor = kNone;
    nodes[i].tip = kNone;
  }
  for (GCHistoryCommit* commit in commits) {
    Node* node = &nodes[commit.autoIncrementID];
    node->time = commit.timeIntervalSinceReferenceDate;
    minTime = MIN(minTime, node->time);
    maxTime = MAX(maxTime, node->time);
    NSArray* parents = commit.parents;
    if (parents.count) {
      node->parent = (uint32_t)[(GCHistoryCommit*)parents[0] autoIncrementID];
      node->merge = parents.count > 1;
      nodes[node->parent].children += 1;
    }
  }
  double totalTime = maxTime - minTime;
  double totalWeeks = floor(totalTime / kWeekInterval) + 1.0;

  // Group branches having the same name locally and on remotes as they are the same logical branch
  // Upstreams are not taken into account as topic branches are often created tracking the branch they are forked from
  NSMutableDictionary* indexes = [[NSMutableDictionary alloc] initWithCapacity:branchCount];  // By short name
  NSMutableDictionary* fullNameIndexes = [[NSMutableDictionary alloc] initWithCapacity:branchCount];  // A short name can look like a full name
  NSMutableArray* names = [[NSMutableArray alloc] initWithCapacity:branchCount];
  for (uint32_t i = 0; i < branchCount; ++i) {
    GCBranch* branch = branches[i];
    NSString* name = i < localCount ? branch.name : [(GCRemoteBranch*)branch branchName];
    [names addObject:(name ? name : branch.name)];
    NSNumber* index = indexes[names[i]];
    if (index) {
      groups[i] = _FindGroup(groups, index.unsignedIntValue);
    } else {
      groups[i] = i;
      indexes[names[i]] = @(i);
    }
    fullNameIndexes[branch.fullName] = @(i);
  }

  // Compute the evidence that groups are the owners of the lines their branches are on
  for (uint32_t i = 0; i < branchCount; ++i) {
    groupSizes[_FindGroup(groups, i)] += 1;
  }
  for (uint32_t i = 0; i < branchCount; ++i) {
    groupEvidences[i] = groupSizes[i];
  }
  for (NSString* name in _CopyDefaultBranchNames(self.repository, self.remoteBranches)) {
    NSNumber* index = fullNameIndexes[name];
    if (index) {
      groupEvidences[_FindGroup(groups, index.unsignedIntValue)] += kDefaultBranchEvidence;
    }
  }

  // Load branch tips
  uint32_t tipCount = 0;
  for (uint32_t i = 0; i < branchCount; ++i) {
    GCHistoryCommit* commit = [(GCHistoryLocalBranch*)branches[i] tipCommit];
    if (commit) {
      branchNodes[i] = (uint32_t)commit.autoIncrementID;
      Node* node = &nodes[branchNodes[i]];
      if (node->tip == kNone) {
        node->tip = tipCount++;
      }
    } else {
      XLOG_DEBUG_UNREACHABLE();
      branchNodes[i] = kNone;
    }
  }
  uint32_t* tipNodes = (uint32_t*)malloc(tipCount * sizeof(uint32_t));
  uint32_t* tipEvidences = (uint32_t*)calloc(tipCount, sizeof(uint32_t));
  double* tipPersistences = (double*)malloc(tipCount * sizeof(double));
  for (uint32_t i = 0; i < branchCount; ++i) {
    if (branchNodes[i] != kNone) {
      Node* node = &nodes[branchNodes[i]];
      uint32_t evidence = groupEvidences[_FindGroup(groups, i)];
      tipEvidences[node->tip] = MAX(tipEvidences[node->tip], evidence);
      if (evidence >= kDefaultBranchEvidence) {
        node->preferred = YES;
      }
    }
  }

  // Sort commits so that they always come after the ones having them as first parent
  uint32_t sorted = 0;
  for (GCHistoryCommit* commit in commits) {
    uint32_t index = (uint32_t)commit.autoIncrementID;
    nodes[index].pending = nodes[index].children;
    if (nodes[index].pending == 0) {
      order[sorted++] = index;
    }
  }
  for (uint32_t i = 0; i < sorted; ++i) {
    uint32_t parent = nodes[order[i]].parent;
    if ((parent != kNone) && (--nodes[parent].pending == 0)) {
      order[sorted++] = parent;
    }
  }
  XLOG_DEBUG_CHECK(sorted == commitCount);

  // Walk commits from leaves to roots to find which child continues the line of each commit
  for (uint32_t i = 0; i < sorted; ++i) {
    uint32_t index = order[i];
    Node* node = &nodes[index];
    node->size += 1;
    if (node->tip != kNone) {
      node->live = YES;
    }
    if (node->parent != kNone) {
      Node* parent = &nodes[node->parent];
      parent->size += node->size;
      if (node->live) {
        if ((parent->heavy == kNone) || _IsHeavier(nodes, index, parent->heavy)) {
          parent->heavy = index;
        }
        parent->live = YES;
        if (node->preferred) {
          parent->preferred = YES;
        }
      }
    }
  }

  // Walk commits from roots to leaves to split them into lines and compute prefix sums
  uint32_t maxDepth = 1;
  uint32_t sortedTips = 0;
  for (uint32_t i = sorted; i > 0; --i) {
    uint32_t index = order[i - 1];
    Node* node = &nodes[index];
    uint32_t integrations = (node->merge ? 1 : 0) + (node->children > 1 ? node->children - 1 : 0);
    if (node->parent != kNone) {
      Node* parent = &nodes[node->parent];
      node->depth = parent->depth + 1;
      node->weeks = parent->weeks + (floor((node->time - minTime) / kWeekInterval) != floor((parent->time - minTime) / kWeekInterval) ? 1 : 0);
      node->integrations = parent->integrations + integrations;
      if (parent->heavy == index) {
        node->base = parent->base;
        node->lower = parent->tip != kNone ? node->parent : parent->lower;
      } else {
        node->base = index;
        node->lower = kNone;
      }
    } else {
      node->depth = 1;
      node->weeks = 1;
      node->integrations = integrations;
      node->base = index;
      node->lower = kNone;
    }
    maxDepth = MAX(maxDepth, node->depth);
    if (node->tip != kNone) {
      tipNodes[sortedTips++] = index;
    }
  }
  XLOG_DEBUG_CHECK(sortedTips == tipCount);
  double logMaxDepth = log1p(maxDepth);

  // Find the anchor of each line by walking branch tips from the bottom to the top of their lines
  for (uint32_t i = 0; i < sortedTips; ++i) {
    Node* node = &nodes[tipNodes[i]];
    Node* base = &nodes[node->base];
    if (base->anchor == kNone) {
      base->anchor = tipNodes[i];
    } else {
      Node* anchor = &nodes[base->anchor];
      uint32_t evidence = tipEvidences[node->tip];
      uint32_t anchorEvidence = tipEvidences[anchor->tip];
      if (evidence > anchorEvidence) {
        base->anchor = tipNodes[i];
      } else if (evidence == anchorEvidence) {
        uint32_t weeks = node->weeks - anchor->weeks;
        uint32_t anchorWeeks = anchor->weeks - base->weeks + 1;
        if ((weeks >= MAX(kTakeoverMinWeeks, kTakeoverMinWeeksRatio * anchorWeeks)) || (node->integrations - anchor->integrations >= kTakeoverMinIntegrations)) {
          base->anchor = tipNodes[i];
        }
      }
    }
  }

  // Compute the persistence of branch tips from the commits they own
  double maxPersistence = 0.0;
  for (uint32_t i = 0; i < sortedTips; ++i) {
    Node* node = &nodes[tipNodes[i]];
    Node* base = &nodes[node->base];
    Stats stats = {0.0, 0.0, 0.0, 0.0};
    if (tipNodes[i] == base->anchor) {
      stats.commits = node->depth - base->depth + 1;
      stats.weeks = node->weeks - base->weeks + 1;
      if (base->parent != kNone) {
        stats.integrations = node->integrations - nodes[base->parent].integrations;
      } else {
        stats.integrations = node->integrations;
        stats.root = totalTime > 0.0 ? (maxTime - base->time) / totalTime : 1.0;
      }
    } else if (node->depth > nodes[base->anchor].depth) {
      Node* lower = &nodes[node->lower];
      stats.commits = node->depth - lower->depth;
      stats.weeks = node->weeks - lower->weeks + 1;
      stats.integrations = node->integrations - lower->integrations;
    }
    double span = sqrt(MIN(stats.weeks / totalWeeks, 1.0));
    double volume = MIN(log1p(stats.commits) / logMaxDepth, 1.0);
    double integration = stats.integrations / (stats.integrations + kIntegrationHalfSaturation);
    double persistence = sqrt(span * (1.0 - (1.0 - volume) * (1.0 - integration)) * (1.0 + stats.root) / 2.0);
    tipPersistences[node->tip] = persistence;
    maxPersistence = MAX(maxPersistence, persistence);
  }

  // Compute the persistence and tip time of groups
  for (uint32_t i = 0; i < branchCount; ++i) {
    groupTimes[i] = -INFINITY;
  }
  for (uint32_t i = 0; i < branchCount; ++i) {
    if (branchNodes[i] != kNone) {
      uint32_t group = _FindGroup(groups, i);
      Node* node = &nodes[branchNodes[i]];
      groupPersistences[group] = MAX(groupPersistences[group], tipPersistences[node->tip]);
      groupTimes[group] = MAX(groupTimes[group], node->time);
    }
  }

  // Mix persistence with recency
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  NSMutableArray* ranks = [[NSMutableArray alloc] initWithCapacity:branchCount];
  for (uint32_t i = 0; i < branchCount; ++i) {
    uint32_t group = _FindGroup(groups, i);
    GCHistoryBranchRank* rank = [[GCHistoryBranchRank alloc] init];
    rank.branch = branches[i];
    rank.persistence = maxPersistence > 0.0 ? groupPersistences[group] / maxPersistence : 0.0;  // The most persistent branch is always the reference
    rank.recency = exp2(-MAX(now - groupTimes[group], 0.0) / kRecencyHalfLife);
    rank.score = (rank.persistence + kRecencyWeight * rank.recency) / (1.0 + kRecencyWeight);
    rank.groupSize = groupSizes[group];
    rank.groupName = names[group];
    [ranks addObject:rank];
  }

  free(tipPersistences);
  free(tipEvidences);
  free(tipNodes);
  free(groupTimes);
  free(groupPersistences);
  free(groupEvidences);
  free(groupSizes);
  free(groups);
  free(branchNodes);
  free(order);
  free(nodes);

  // Sort branches keeping the ones from the same group together, largest groups first if scores are equal
  [ranks sortUsingComparator:^NSComparisonResult(GCHistoryBranchRank* rank1, GCHistoryBranchRank* rank2) {
    if (rank1.score > rank2.score) {
      return NSOrderedAscending;
    }
    if (rank1.score < rank2.score) {
      return NSOrderedDescending;
    }
    if (rank1.groupSize != rank2.groupSize) {
      return rank1.groupSize > rank2.groupSize ? NSOrderedAscending : NSOrderedDescending;
    }
    NSComparisonResult result = [rank1.groupName compare:rank2.groupName];
    if (result != NSOrderedSame) {
      return result;
    }
    BOOL remote1 = [rank1.branch isKindOfClass:[GCRemoteBranch class]];
    BOOL remote2 = [rank2.branch isKindOfClass:[GCRemoteBranch class]];
    if (remote1 != remote2) {
      return remote1 ? NSOrderedDescending : NSOrderedAscending;
    }
    return [rank1.branch.name compare:rank2.branch.name];
  }];
  return ranks;
}

@end
