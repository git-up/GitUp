#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>

// Core Text layout of a branch title, cached on its GIBranch by GIGraphView as laying it out is expensive
@interface GIBranchTitleLayout : NSObject
- (instancetype)initWithFrame:(CTFrameRef)frame ellipsisToken:(CTLineRef)ellipsisToken size:(CGSize)size textRect:(CGRect)textRect;  // Retains the frame and the ellipsis token
@property(nonatomic) NSUInteger generation;  // Layout is rebuilt when it no longer matches the generation of the graph view
@property(nonatomic, readonly) CTFrameRef frame;  // NULL if the title is empty
@property(nonatomic, readonly) CTLineRef ellipsisToken;  // NULL if the title is empty
@property(nonatomic, readonly) CGSize size;
@property(nonatomic, readonly) CGRect textRect;
@end
