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

#import "BranchListViewController.h"

#import <GitUpKit/GitUpKit.h>

#define kViewWidth 261.0
#define kMargin 8.0
#define kFooterHeight 41.0
#define kRowHeight 22.0
#define kMinDoneButtonWidth 72.0
#define kDisclosureWidth 8.0  // Visible width of a disclosure triangle
#define kDisclosureSpacing 5.0
#define kLabelPadding 2.0  // Horizontal padding inside a label

@interface BranchListViewController () <NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate>
- (void)_toggleSelectedRows;
- (void)_focusSearchField;
- (BOOL)_hasFilter;
- (void)_clearFilter;
- (void)_typeInFilter:(NSString*)characters;
- (void)_deleteBackwardInFilter;
- (IBAction)_finish:(id)sender;
@end

@implementation BranchListGroup

- (instancetype)initWithIdentifier:(NSString*)identifier title:(NSString*)title branches:(NSArray<GCBranch*>*)branches {
  if ((self = [super init])) {
    _identifier = [identifier copy];
    _title = [title copy];
    _branches = [branches copy];
  }
  return self;
}

@end

// Group as listed i.e. with only the branches matching the search field
@interface BranchListSection : NSObject
@property(nonatomic, strong) BranchListGroup* group;
@property(nonatomic, strong) NSArray<GCBranch*>* branches;
@end

@implementation BranchListSection
@end

@interface BranchCellView : NSTableCellView
@property(nonatomic, readonly) NSButton* checkbox;
@property(nonatomic, readonly) NSTextField* detailField;
@property(nonatomic, readonly) NSImageView* followIcon;  // Shown before the detail field
@end

@implementation BranchCellView

- (instancetype)initWithTarget:(id)target action:(SEL)action {
  if ((self = [super initWithFrame:NSZeroRect])) {
    _checkbox = [NSButton checkboxWithTitle:@"" target:target action:action];
    _checkbox.controlSize = NSControlSizeSmall;
    _checkbox.allowsMixedState = YES;
    _checkbox.refusesFirstResponder = YES;  // The outline view handles the keyboard
    NSTextField* textField = [NSTextField labelWithString:@""];
    textField.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [textField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.textField = textField;  // Lets the cell adapt the text color to the selection
    _detailField = [NSTextField labelWithString:@""];
    _detailField.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
    [_detailField setContentHuggingPriority:NSLayoutPriorityDefaultHigh forOrientation:NSLayoutConstraintOrientationHorizontal];
    _followIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"dot.radiowaves.left.and.right" accessibilityDescription:NSLocalizedString(@"Following", nil)]];
    _followIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:10.0 weight:NSFontWeightRegular];
    _followIcon.contentTintColor = [NSColor secondaryLabelColor];
    NSStackView* details = [NSStackView stackViewWithViews:@[ _followIcon, _detailField ]];  // Takes no room for the icon when hidden
    details.spacing = 3.0;
    [details setHuggingPriority:NSLayoutPriorityDefaultHigh forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView* subview in @[ _checkbox, textField, details ]) {
      subview.translatesAutoresizingMaskIntoConstraints = NO;
      [self addSubview:subview];
    }
    [NSLayoutConstraint activateConstraints:@[
      [_checkbox.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
      [_checkbox.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
      [textField.leadingAnchor constraintEqualToAnchor:_checkbox.trailingAnchor
                                              constant:5.0],
      [textField.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
      [details.leadingAnchor constraintGreaterThanOrEqualToAnchor:textField.trailingAnchor
                                                         constant:6.0],
      [details.trailingAnchor constraintEqualToAnchor:self.trailingAnchor
                                             constant:kLabelPadding],
      [details.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];
  }
  return self;
}

// Text fields adapt to the selection by themselves but not the icon
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
  [super setBackgroundStyle:style];
  _followIcon.contentTintColor = style == NSBackgroundStyleEmphasized ? [NSColor alternateSelectedControlTextColor] : [NSColor secondaryLabelColor];
}

@end

// Outline view keeping the focus while the user types to filter its rows and toggling the selected rows with Space
@interface BranchOutlineView : NSOutlineView
@property(nonatomic, weak) BranchListViewController* controller;
@end

@implementation BranchOutlineView

- (void)keyDown:(NSEvent*)event {
  NSString* characters = event.characters;
  unichar character = characters.length ? [characters characterAtIndex:0] : 0;
  BOOL command = (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) != 0;
  if (character == ' ') {  // Branch names cannot contain spaces
    [_controller _toggleSelectedRows];
  } else if ((character == NSCarriageReturnCharacter) || (character == NSEnterCharacter)) {  // Same as the default button
    [_controller _finish:nil];
  } else if (character == 0x1B) {  // Esc closes the view if there is no filter to clear
    if ([_controller _hasFilter]) {
      [_controller _clearFilter];
    } else {
      [_controller _finish:nil];
    }
  } else if ((character == NSDeleteCharacter) || (character == NSBackspaceCharacter)) {
    [_controller _deleteBackwardInFilter];
  } else if (!command && (character > ' ') && (character != NSTabCharacter) && ((character < 0xF700) || (character > 0xF8FF))) {  // Skip control and function keys
    [_controller _typeInFilter:characters];
  } else {
    [super keyDown:event];  // Includes the arrow keys to move the selection and to expand or collapse groups
  }
}

// Align the disclosure triangles and the trailing texts with the edges of the search field
- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row {
  NSRect frame = [super frameOfOutlineCellAtRow:row];
  if (!NSIsEmptyRect(frame)) {
    frame.origin.x = kMargin - (frame.size.width - kDisclosureWidth) / 2.0;  // The triangle is centered in its frame
  }
  return frame;
}

- (NSRect)frameOfCellAtColumn:(NSInteger)column row:(NSInteger)row {
  NSRect frame = [super frameOfCellAtColumn:column row:row];
  frame.origin.x = kMargin + kDisclosureWidth + kDisclosureSpacing + [self levelForRow:row] * self.indentationPerLevel;
  frame.size.width = NSMaxX([self rectOfColumn:column]) - kMargin - frame.origin.x;
  return frame;
}

// The menu item for Command-F is disabled while this view is on screen
- (BOOL)performKeyEquivalent:(NSEvent*)event {
  if ((self.window.firstResponder == self) && ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand) && [event.charactersIgnoringModifiers isEqualToString:@"f"]) {
    [_controller _focusSearchField];
    return YES;
  }
  return [super performKeyEquivalent:event];
}

@end

static NSString* _FormatAge(NSTimeInterval age) {
  if (age < 60.0) {
    return NSLocalizedString(@"now", nil);
  }
  if (age < 3600.0) {
    return [NSString stringWithFormat:NSLocalizedString(@"%lum", nil), (unsigned long)(age / 60.0)];
  }
  if (age < 24.0 * 3600.0) {
    return [NSString stringWithFormat:NSLocalizedString(@"%luh", nil), (unsigned long)(age / 3600.0)];
  }
  NSUInteger days = age / (24.0 * 3600.0);
  if (days < 14) {
    return [NSString stringWithFormat:NSLocalizedString(@"%lud", nil), (unsigned long)days];
  }
  if (days < 61) {
    return [NSString stringWithFormat:NSLocalizedString(@"%luw", nil), (unsigned long)(days / 7)];
  }
  if (days < 730) {
    return [NSString stringWithFormat:NSLocalizedString(@"%lumo", nil), (unsigned long)(days / 30.44)];
  }
  return [NSString stringWithFormat:NSLocalizedString(@"%luy", nil), (unsigned long)(days / 365.25)];
}

@implementation BranchListViewController {
  NSSearchField* _searchField;
  BranchOutlineView* _outlineView;
  NSTextField* _statusField;
  NSButton* _showAllButton;
  NSArray<BranchListSection*>* _sections;  // Groups with branches matching the search field
  NSDictionary<NSString*, NSArray<GCBranch*>*>* _upstreamOwners;  // Local branches by full name of their upstream
  NSDictionary<NSString*, NSString*>* _groupIdentifiers;  // Group identifiers by full name of their branches
  BOOL _updatingExpansion;
}

- (instancetype)init {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _groups = @[];
    _selectedNames = [NSSet set];
    _expandedGroupIdentifiers = [NSSet set];
  }
  return self;
}

- (void)loadView {
  NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kViewWidth, 500)];
  view.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
  NSFont* smallFont = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];

  NSBox* separator = [[NSBox alloc] init];
  separator.boxType = NSBoxSeparator;
  NSBox* headerLine = [[NSBox alloc] init];
  headerLine.boxType = NSBoxSeparator;
  NSBox* footerLine = [[NSBox alloc] init];
  footerLine.boxType = NSBoxSeparator;

  _searchField = [[NSSearchField alloc] init];
  _searchField.placeholderString = NSLocalizedString(@"Type to Filter", nil);
  _searchField.controlSize = NSControlSizeSmall;
  _searchField.font = smallFont;
  _searchField.sendsSearchStringImmediately = YES;  // Filtering is cheap so there is no need to wait for the user to stop typing
  _searchField.delegate = self;
  _searchField.target = self;
  _searchField.action = @selector(_search:);

  _outlineView = [[BranchOutlineView alloc] init];
  _outlineView.controller = self;
  _outlineView.allowsMultipleSelection = YES;
  _outlineView.style = NSTableViewStyleFullWidth;  // Rows go from edge to edge like in the other side views
  _outlineView.headerView = nil;
  _outlineView.rowHeight = kRowHeight;
  _outlineView.intercellSpacing = NSMakeSize(0.0, 0.0);
  _outlineView.indentationPerLevel = 14.0;
  _outlineView.backgroundColor = [NSColor controlBackgroundColor];
  NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"branch"];
  [_outlineView addTableColumn:column];
  _outlineView.outlineTableColumn = column;
  _outlineView.autoresizesOutlineColumn = NO;  // The column must not follow the width of the rows on screen but the one of the view
  _outlineView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
  _outlineView.dataSource = self;
  _outlineView.delegate = self;

  NSScrollView* scrollView = [[NSScrollView alloc] init];
  scrollView.documentView = _outlineView;
  scrollView.hasVerticalScroller = YES;
  scrollView.backgroundColor = [NSColor controlBackgroundColor];

  _statusField = [NSTextField labelWithString:@""];
  _statusField.font = smallFont;
  _statusField.textColor = [NSColor secondaryLabelColor];
  _statusField.lineBreakMode = NSLineBreakByTruncatingTail;
  [_statusField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

  _showAllButton = [NSButton buttonWithTitle:NSLocalizedString(@"Show All", nil) target:self action:@selector(_showAll:)];
  _showAllButton.bordered = NO;
  _showAllButton.font = smallFont;
  _showAllButton.contentTintColor = [NSColor linkColor];
  _showAllButton.toolTip = NSLocalizedString(@"Select all groups to show all branches, including the ones created later", nil);
  NSButton* doneButton = [NSButton buttonWithTitle:NSLocalizedString(@"Done", nil) target:self action:@selector(_finish:)];
  doneButton.keyEquivalent = @"\r";  // Default button

  NSLayoutGuide* footer = [[NSLayoutGuide alloc] init];
  [view addLayoutGuide:footer];
  for (NSView* subview in @[ scrollView, separator, headerLine, footerLine, _searchField, _statusField, _showAllButton, doneButton ]) {
    subview.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:subview];
  }
  [NSLayoutConstraint activateConstraints:@[
    [separator.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
    [separator.topAnchor constraintEqualToAnchor:view.topAnchor],  // Up to the top of the window like in the other side views
    [separator.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
    [separator.widthAnchor constraintEqualToConstant:1.0],

    [_searchField.leadingAnchor constraintEqualToAnchor:separator.trailingAnchor
                                               constant:kMargin],
    [_searchField.trailingAnchor constraintEqualToAnchor:view.trailingAnchor
                                                constant:-kMargin],
    [_searchField.topAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.topAnchor
                                           constant:kMargin],  // The view extends under the toolbar and the tab bar of the window

    [headerLine.leadingAnchor constraintEqualToAnchor:separator.trailingAnchor],
    [headerLine.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [headerLine.topAnchor constraintEqualToAnchor:_searchField.bottomAnchor
                                         constant:kMargin],
    [headerLine.heightAnchor constraintEqualToConstant:1.0],

    [scrollView.leadingAnchor constraintEqualToAnchor:separator.trailingAnchor],
    [scrollView.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [scrollView.topAnchor constraintEqualToAnchor:headerLine.bottomAnchor],
    [scrollView.bottomAnchor constraintEqualToAnchor:footerLine.topAnchor],

    [footerLine.leadingAnchor constraintEqualToAnchor:separator.trailingAnchor],
    [footerLine.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [footerLine.bottomAnchor constraintEqualToAnchor:footer.topAnchor],
    [footerLine.heightAnchor constraintEqualToConstant:1.0],

    [footer.leadingAnchor constraintEqualToAnchor:separator.trailingAnchor
                                         constant:kMargin],
    [footer.trailingAnchor constraintEqualToAnchor:view.trailingAnchor
                                          constant:-kMargin],
    [footer.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
    [footer.heightAnchor constraintEqualToConstant:kFooterHeight],

    [_statusField.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
    [_statusField.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
    [_showAllButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:_statusField.trailingAnchor
                                                              constant:kMargin],
    [_showAllButton.firstBaselineAnchor constraintEqualToAnchor:_statusField.firstBaselineAnchor],
    [doneButton.leadingAnchor constraintEqualToAnchor:_showAllButton.trailingAnchor
                                             constant:kMargin],
    [doneButton.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
    [doneButton.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
    [doneButton.widthAnchor constraintGreaterThanOrEqualToConstant:kMinDoneButtonWidth],
  ]];
  self.view = view;

  [self _reload];
}

- (void)viewDidLayout {
  [super viewDidLayout];

  [_outlineView sizeLastColumnToFit];
}

- (NSView*)preferredFirstResponder {
  return _outlineView;  // The list has the focus and forwards what the user types to the search field
}

- (void)setGroups:(NSArray<BranchListGroup*>*)groups {
  _groups = [groups copy];
  NSMutableDictionary* owners = [[NSMutableDictionary alloc] init];
  NSMutableDictionary* identifiers = [[NSMutableDictionary alloc] init];
  for (BranchListGroup* group in _groups) {
    for (GCBranch* branch in group.branches) {
      identifiers[branch.fullName] = group.identifier;
      if ([branch isKindOfClass:[GCHistoryLocalBranch class]]) {
        GCBranch* upstream = [(GCHistoryLocalBranch*)branch upstream];
        if (upstream) {
          NSMutableArray* array = owners[upstream.fullName];
          if (array == nil) {
            array = [[NSMutableArray alloc] init];
            owners[upstream.fullName] = array;
          }
          [array addObject:branch];
        }
      }
    }
  }
  _upstreamOwners = owners;
  _groupIdentifiers = identifiers;
  [self _reload];
}

- (BOOL)_isSelectedBranch:(GCBranch*)branch {
  return [_selectedNames containsObject:branch.fullName] || [_selectedNames containsObject:_groupIdentifiers[branch.fullName]];
}

// Returns the selected local branch whose upstream is the branch if any, as the map shows upstreams along with their local branches
- (GCBranch*)_selectedOwnerOfUpstream:(GCBranch*)branch {
  for (GCBranch* owner in _upstreamOwners[branch.fullName]) {
    if ([self _isSelectedBranch:owner]) {
      return owner;
    }
  }
  return nil;
}

- (void)setHiddenBranchCount:(NSUInteger)count {
  _hiddenBranchCount = count;
  [self _updateStatus];
}

- (void)setCurrentBranchName:(NSString*)name {
  _currentBranchName = [name copy];
  [self _reloadRows];
}

- (void)setSelectedNames:(NSSet<NSString*>*)names {
  _selectedNames = [names copy];
  [self _reloadRows];
  [self _updateStatus];
}

- (void)setExpandedGroupIdentifiers:(NSSet<NSString*>*)identifiers {
  _expandedGroupIdentifiers = [identifiers copy];
  [self _updateExpansion];
}

// Preserves the selected rows
- (void)_reloadRows {
  [_outlineView reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _outlineView.numberOfRows)] columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}

// All the groups are expanded while filtering so that the matching branches can be seen
- (void)_updateExpansion {
  _updatingExpansion = YES;
  BOOL filtering = [self _hasFilter];
  for (BranchListSection* section in _sections) {
    if (filtering || [_expandedGroupIdentifiers containsObject:section.group.identifier]) {
      [_outlineView expandItem:section];
    } else {
      [_outlineView collapseItem:section];
    }
  }
  _updatingExpansion = NO;
}

static NSString* _NameForItem(id item) {
  return [item isKindOfClass:[BranchListSection class]] ? [(BranchListSection*)item group].identifier : [(GCBranch*)item fullName];
}

- (void)_reload {
  NSInteger row = _outlineView.selectedRow;
  NSString* name = row >= 0 ? _NameForItem([_outlineView itemAtRow:row]) : nil;
  NSString* query = _searchField.stringValue;
  NSMutableArray* sections = [[NSMutableArray alloc] init];
  for (BranchListGroup* group in _groups) {
    NSArray* branches = group.branches;
    if (query.length) {
      branches = [branches filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(GCBranch* branch, NSDictionary* bindings) {
                             return [branch.name rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
                           }]];
    }
    if (branches.count) {
      BranchListSection* section = [[BranchListSection alloc] init];
      section.group = group;
      section.branches = branches;
      [sections addObject:section];
    }
  }
  _sections = sections;
  [_outlineView reloadData];
  [self _updateExpansion];

  // Keep the same row selected if still listed, otherwise select the first one, or the first match, so that it can be toggled right away from the keyboard
  row = (query.length && (_outlineView.numberOfRows > 1)) ? 1 : 0;
  if (name) {
    for (NSInteger i = 0, count = _outlineView.numberOfRows; i < count; ++i) {
      if ([_NameForItem([_outlineView itemAtRow:i]) isEqualToString:name]) {
        row = i;
        break;
      }
    }
  }
  if (row < _outlineView.numberOfRows) {
    [_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_outlineView scrollRowToVisible:row];
  }
  [self _updateStatus];
}

- (BOOL)_isFollowingGroup:(BranchListGroup*)group {
  return [_selectedNames containsObject:group.identifier];
}

// Ticks all the items unless they are all ticked already
// Ticking a group follows it while ticking branches selects only these, so groups are ignored if there are also branches that can be ticked
- (void)_toggleItems:(NSArray*)items {
  NSMutableArray* sections = [[NSMutableArray alloc] init];
  NSMutableArray* names = [[NSMutableArray alloc] init];
  for (id item in items) {
    if ([item isKindOfClass:[BranchListSection class]]) {
      [sections addObject:item];
    } else if (![self _isFollowingGroup:[(BranchListSection*)[_outlineView parentForItem:item] group]] && ![self _selectedOwnerOfUpstream:item]) {  // Branches of followed groups and upstreams of selected branches cannot be changed
      [names addObject:[(GCBranch*)item fullName]];
    }
  }
  BOOL follow = NO;
  if (names.count) {
    [sections removeAllObjects];
  } else if (sections.count) {
    for (BranchListSection* section in sections) {
      [names addObject:section.group.identifier];
    }
    follow = YES;
  } else {
    return;
  }
  NSSet* set = [NSSet setWithArray:names];
  NSMutableSet* selectedNames = [_selectedNames mutableCopy];
  if ([set isSubsetOfSet:selectedNames]) {
    [selectedNames minusSet:set];
    follow = NO;
  } else {
    [selectedNames unionSet:set];
  }
  [self _setSelectedNames:selectedNames];

  // The branches of a group that is followed are all selected so there is not much to see
  if (follow && ![self _hasFilter]) {
    for (BranchListSection* section in sections) {
      [_outlineView collapseItem:section];
    }
  }
}

- (void)_toggleSelectedRows {
  NSMutableArray* items = [[NSMutableArray alloc] init];
  [_outlineView.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger row, BOOL* stop) {
    [items addObject:[_outlineView itemAtRow:row]];
  }];
  [self _toggleItems:items];
}

- (void)_focusSearchField {
  [self.view.window makeFirstResponder:_searchField];
}

- (void)_focusList {
  [self.view.window makeFirstResponder:_outlineView];
}

- (BOOL)_hasFilter {
  return _searchField.stringValue.length > 0;
}

- (void)_setFilter:(NSString*)filter {
  _searchField.stringValue = filter;
  [self _reload];
}

- (void)_clearFilter {
  [self _setFilter:@""];
}

- (void)_typeInFilter:(NSString*)characters {
  [self _setFilter:[_searchField.stringValue stringByAppendingString:characters]];
}

- (void)_deleteBackwardInFilter {
  NSString* filter = _searchField.stringValue;
  if (filter.length) {
    [self _setFilter:[filter substringToIndex:[filter rangeOfComposedCharacterSequenceAtIndex:(filter.length - 1)].location]];
  }
}

- (NSUInteger)_countSelectedBranchesInGroup:(BranchListGroup*)group {
  if ([self _isFollowingGroup:group]) {
    return group.branches.count;
  }
  NSUInteger count = 0;
  for (GCBranch* branch in group.branches) {
    if ([_selectedNames containsObject:branch.fullName] || [self _selectedOwnerOfUpstream:branch]) {
      ++count;
    }
  }
  return count;
}

- (void)_updateStatus {
  NSUInteger count = 0;
  NSUInteger total = 0;
  for (BranchListGroup* group in _groups) {
    count += [self _countSelectedBranchesInGroup:group];
    total += group.branches.count;
  }
  NSString* status;
  NSString* toolTip;
  BOOL followingAll = YES;
  for (BranchListGroup* group in _groups) {
    if (![self _isFollowingGroup:group]) {
      followingAll = NO;
      break;
    }
  }
  if (count < total) {
    status = [NSString stringWithFormat:NSLocalizedString(@"%lu of %lu", nil), count, total];
    toolTip = [NSString stringWithFormat:NSLocalizedString(@"The map shows %lu of %lu branches.", nil), count, total];
  } else {
    status = [NSString stringWithFormat:NSLocalizedString(@"All %lu", nil), total];
    toolTip = NSLocalizedString(@"The map shows all branches.", nil);
  }
  if (_hiddenBranchCount) {
    status = [status stringByAppendingFormat:NSLocalizedString(@" · %lu hidden", nil), _hiddenBranchCount];
    toolTip = [toolTip stringByAppendingFormat:NSLocalizedString(@" %lu more are hidden by the options in the Show menu.", nil), _hiddenBranchCount];
  }
  _statusField.stringValue = status;
  _statusField.toolTip = toolTip;
  _showAllButton.enabled = !followingAll;
}

- (void)_setSelectedNames:(NSSet<NSString*>*)names {
  self.selectedNames = names;
  [_delegate branchListViewControllerDidChangeSelection:self];
}

#pragma mark - NSOutlineViewDataSource

- (NSInteger)outlineView:(NSOutlineView*)outlineView numberOfChildrenOfItem:(id)item {
  return item ? [(BranchListSection*)item branches].count : _sections.count;
}

- (id)outlineView:(NSOutlineView*)outlineView child:(NSInteger)index ofItem:(id)item {
  return item ? [(BranchListSection*)item branches][index] : _sections[index];
}

- (BOOL)outlineView:(NSOutlineView*)outlineView isItemExpandable:(id)item {
  return [item isKindOfClass:[BranchListSection class]];
}

#pragma mark - NSOutlineViewDelegate

- (NSView*)outlineView:(NSOutlineView*)outlineView viewForTableColumn:(NSTableColumn*)tableColumn item:(id)item {
  BranchCellView* view = [outlineView makeViewWithIdentifier:tableColumn.identifier owner:self];
  if (view == nil) {
    view = [[BranchCellView alloc] initWithTarget:self action:@selector(_toggle:)];
    view.identifier = tableColumn.identifier;
  }
  CGFloat fontSize = [NSFont systemFontSizeForControlSize:NSControlSizeSmall];
  if ([item isKindOfClass:[BranchListSection class]]) {
    BranchListGroup* group = [(BranchListSection*)item group];
    NSUInteger count = [self _countSelectedBranchesInGroup:group];
    view.textField.stringValue = group.title;
    view.textField.font = [NSFont systemFontOfSize:fontSize weight:NSFontWeightMedium];
    view.textField.textColor = [NSColor labelColor];
    view.detailField.textColor = [NSColor secondaryLabelColor];
    view.checkbox.enabled = YES;
    if ([self _isFollowingGroup:group]) {
      view.checkbox.state = NSControlStateValueOn;
      view.followIcon.hidden = NO;
      view.detailField.stringValue = NSLocalizedString(@"all", nil);
      view.toolTip = NSLocalizedString(@"All the branches of this group are selected, including the ones created later", nil);
    } else {
      view.followIcon.hidden = YES;
      view.checkbox.state = count ? NSControlStateValueMixed : NSControlStateValueOff;
      view.detailField.stringValue = count ? [NSString stringWithFormat:NSLocalizedString(@"%lu of %lu", nil), count, group.branches.count] : @"";
      view.toolTip = nil;
    }
  } else {
    GCHistoryLocalBranch* branch = item;  // Or GCHistoryRemoteBranch
    BOOL following = [self _isFollowingGroup:[(BranchListSection*)[outlineView parentForItem:item] group]];
    BOOL current = _currentBranchName && [branch.fullName isEqualToString:_currentBranchName];
    view.textField.stringValue = [branch isKindOfClass:[GCRemoteBranch class]] ? [(GCRemoteBranch*)branch branchName] : branch.name;
    view.textField.font = current ? [NSFont boldSystemFontOfSize:fontSize] : [NSFont systemFontOfSize:fontSize];
    GCBranch* owner = following ? nil : [self _selectedOwnerOfUpstream:branch];
    BOOL locked = following || owner;
    view.textField.textColor = locked ? [NSColor secondaryLabelColor] : [NSColor labelColor];
    view.detailField.textColor = locked ? [NSColor tertiaryLabelColor] : [NSColor secondaryLabelColor];
    view.detailField.stringValue = branch.tipCommit ? _FormatAge([NSDate timeIntervalSinceReferenceDate] - branch.tipCommit.timeIntervalSinceReferenceDate) : @"";
    view.followIcon.hidden = YES;
    view.checkbox.enabled = !locked;
    view.checkbox.state = locked || [_selectedNames containsObject:branch.fullName] ? NSControlStateValueOn : NSControlStateValueOff;
    view.toolTip = owner ? [NSString stringWithFormat:NSLocalizedString(@"%@ is shown along with its local branch %@", nil), branch.name, owner.name] : branch.name;
  }
  return view;
}

- (void)_didExpand:(BOOL)expanded item:(BranchListSection*)section {
  if (!_updatingExpansion && ![self _hasFilter]) {
    NSMutableSet* identifiers = [_expandedGroupIdentifiers mutableCopy];
    if (expanded) {
      [identifiers addObject:section.group.identifier];
    } else {
      [identifiers removeObject:section.group.identifier];
    }
    _expandedGroupIdentifiers = [identifiers copy];
    [_delegate branchListViewControllerDidChangeExpandedGroups:self];
  }
}

- (void)outlineViewItemDidExpand:(NSNotification*)notification {
  [self _didExpand:YES item:notification.userInfo[@"NSObject"]];
}

- (void)outlineViewItemDidCollapse:(NSNotification*)notification {
  [self _didExpand:NO item:notification.userInfo[@"NSObject"]];
}

#pragma mark - NSSearchFieldDelegate

// The search field only has the focus when the user wants to edit the filter, so give it back to the list as soon as possible
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)selector {
  if (selector == @selector(moveDown:)) {
    [self _focusList];
    return YES;
  }
  if ((selector == @selector(insertNewline:)) || ((selector == @selector(cancelOperation:)) && ![self _hasFilter])) {
    [_delegate branchListViewControllerDidFinish:self];
    return YES;
  }
  return NO;
}

#pragma mark - Actions

- (IBAction)_search:(id)sender {
  [self _reload];
}

// Clicking the checkbox of a selected row applies to all the selected rows
- (IBAction)_toggle:(NSButton*)sender {
  NSInteger row = [_outlineView rowForView:sender];
  if (row >= 0) {
    if ([_outlineView isRowSelected:row]) {
      [self _toggleSelectedRows];
    } else {
      [self _toggleItems:@[ [_outlineView itemAtRow:row] ]];
    }
    [self _reloadRows];  // The checkbox changed its state by itself
  }
}

- (IBAction)_showAll:(id)sender {
  NSMutableSet* names = [[NSMutableSet alloc] init];
  for (BranchListGroup* group in _groups) {
    [names addObject:group.identifier];
  }
  [self _setSelectedNames:names];
}

- (IBAction)_finish:(id)sender {
  [_delegate branchListViewControllerDidFinish:self];
}

@end
