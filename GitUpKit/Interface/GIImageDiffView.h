#import <AppKit/AppKit.h>

@class GIImageDiffView;

@protocol GIImageDiffViewDelegate <NSObject>
@optional
- (void)imageDiffViewDidUpdateLayout:(GIImageDiffView*)view;
@end

@interface GIImageDiffView : NSView
@property(nonatomic, weak) id<GIImageDiffViewDelegate> delegate;
@property(nonatomic, strong) GCDiffDelta* delta;

- (id)initWithRepository:(GCLiveRepository*)repository;
- (CGFloat)desiredHeightForWidth:(CGFloat)width;
@end
