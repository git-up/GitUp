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

#import <AppKit/AppKit.h>

@class BranchListViewController, GCBranch;

@protocol BranchListViewControllerDelegate <NSObject>
- (void)branchListViewControllerDidChangeSelection:(BranchListViewController*)controller;
- (void)branchListViewControllerDidChangeExpandedGroups:(BranchListViewController*)controller;
- (void)branchListViewControllerDidFinish:(BranchListViewController*)controller;
@end

@interface BranchListGroup : NSObject
@property(nonatomic, readonly) NSString* identifier;  // Name to select to follow the group i.e. to select all its branches, even the ones created later
@property(nonatomic, readonly) NSString* title;
@property(nonatomic, readonly) NSArray<GCBranch*>* branches;  // GCHistoryLocalBranch or GCHistoryRemoteBranch in display order
- (instancetype)initWithIdentifier:(NSString*)identifier title:(NSString*)title branches:(NSArray<GCBranch*>*)branches;
@end

// Side view listing groups of branches with checkboxes to select the ones of interest
@interface BranchListViewController : NSViewController
@property(nonatomic, weak) id<BranchListViewControllerDelegate> delegate;
@property(nonatomic, copy) NSArray<BranchListGroup*>* groups;  // In display order
@property(nonatomic) NSUInteger hiddenBranchCount;  // Number of branches that are not listed because of the map options
@property(nonatomic, copy) NSString* currentBranchName;  // Full name of the branch to emphasize if any
@property(nonatomic, copy) NSSet<NSString*>* selectedNames;  // Full names of the selected branches and identifiers of the followed groups - May contain names that are not listed
@property(nonatomic, copy) NSSet<NSString*>* expandedGroupIdentifiers;
@property(nonatomic, readonly) NSView* preferredFirstResponder;
@end
