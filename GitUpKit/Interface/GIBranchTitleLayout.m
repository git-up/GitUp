#if !__has_feature(objc_arc)
#error This file requires ARC
#endif

#import "GIBranchTitleLayout.h"

@implementation GIBranchTitleLayout

- (instancetype)initWithFrame:(CTFrameRef)frame ellipsisToken:(CTLineRef)ellipsisToken size:(CGSize)size textRect:(CGRect)textRect {
  if ((self = [super init])) {
    _frame = frame ? (CTFrameRef)CFRetain(frame) : NULL;
    _ellipsisToken = ellipsisToken ? (CTLineRef)CFRetain(ellipsisToken) : NULL;
    _size = size;
    _textRect = textRect;
  }
  return self;
}

- (void)dealloc {
  if (_frame) {
    CFRelease(_frame);
  }
  if (_ellipsisToken) {
    CFRelease(_ellipsisToken);
  }
}

@end
