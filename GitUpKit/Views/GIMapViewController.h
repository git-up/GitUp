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

#import <GitUpKit/GIViewController+Utilities.h>

#import <GitUpKit/GCLiveRepository+Conflicts.h>
#import <GitUpKit/GCRepository.h>

@class GIMapViewController, GIGraph, GINode, GCHistory, GCHistoryCommit, GCCommit, GCBranch;

@protocol GIMapViewControllerDelegate <GCMergeConflictResolver>
- (void)mapViewControllerDidReloadGraph:(GIMapViewController*)controller;
- (void)mapViewControllerDidChangeSelection:(GIMapViewController*)controller;

- (void)mapViewController:(GIMapViewController*)controller quickViewCommit:(GCHistoryCommit*)commit;
- (void)mapViewController:(GIMapViewController*)controller diffCommit:(GCHistoryCommit*)commit withOtherCommit:(GCHistoryCommit*)otherCommit;
- (void)mapViewController:(GIMapViewController*)controller rewriteCommit:(GCHistoryCommit*)commit;
- (void)mapViewController:(GIMapViewController*)controller splitCommit:(GCHistoryCommit*)commit;
@end

@interface GIMapViewController : GIViewController <NSUserInterfaceValidations>
@property(nonatomic, weak) id<GIMapViewControllerDelegate> delegate;
@property(nonatomic, readonly) GIGraph* graph;
@property(nonatomic, readonly) GCHistoryCommit* selectedCommit;  // Nil if no commit is selected
@property(nonatomic, strong) GCHistory* previewHistory;
@property(nonatomic) BOOL forceShowAllTips;
@property(nonatomic, copy) NSSet<NSString*>* branchesOfInterest;  // Full names of the branches and names of the branch groups to restrict the map to (HEAD is always shown) - Saved in the repository user info - Nil (the default) shows all branches - The map is not restricted either if all the branches that can be shown are included
- (NSString*)branchGroupForBranch:(GCBranch*)branch;  // "refs/heads/" or "refs/remotes/<remote>/" - A group of interest includes all its branches, even the ones created later
- (BOOL)canShowBranch:(GCBranch*)branch;  // Returns NO if the tip of this GCHistoryLocalBranch or GCHistoryRemoteBranch of the repository history is hidden by the current options
- (BOOL)selectCommit:(GCCommit*)commit;  // Also scrolls if needed to ensure commit is visible - Returns YES if commit was selected
- (GINode*)nodeForCommit:(GCCommit*)commit;
- (NSPoint)positionInViewForCommit:(GCCommit*)commit;

- (IBAction)toggleTagLabels:(id)sender;
- (IBAction)toggleBranchLabels:(id)sender;
- (IBAction)toggleVirtualTips:(id)sender;
- (IBAction)toggleTagTips:(id)sender;
- (IBAction)toggleRemoteBranchTips:(id)sender;
- (IBAction)toggleStaleBranchTips:(id)sender;

- (IBAction)fetchAllRemoteBranches:(id)sender;
- (IBAction)fetchAllRemoteTags:(id)sender;
- (IBAction)fetchAndPruneAllRemoteTags:(id)sender;

- (IBAction)pushAllLocalBranches:(id)sender;
- (IBAction)pushAllTags:(id)sender;
- (IBAction)pullCurrentBranch:(id)sender;
- (IBAction)pushCurrentBranch:(id)sender;
- (IBAction)pushCurrentCommitTags:(id)sender;
@end
