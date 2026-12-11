#if !__has_feature(objc_arc)
#error This file requires ARC
#endif

#import "GIPrivate.h"
#import <GitUpKit/GILaunchServicesLocator.h>
#import <QuartzCore/CATransaction.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>

#define kImageInset 10
#define kBorderWidth 8
#define kDividerWidth 2
#define kMaxImageDimension 4000
#define kStatusBannerHeight 24
#define kMissingOnlyHeight 84
#define kMinNonPointerCacheFileSize 1024

@interface GIImageDiffView ()
@property(nonatomic, strong) NSPanGestureRecognizer* panGestureRecognizer;
@property(nonatomic, strong) NSClickGestureRecognizer* clickGestureRecognizer;
@property(nonatomic, strong) GCLiveRepository* repository;
@property(nonatomic, strong) NSImageView* oldImageView;
@property(nonatomic, strong) NSImageView* currentImageView;
@property(nonatomic, strong) CALayer* oldImageMaskLayer;
@property(nonatomic, strong) CALayer* currentImageMaskLayer;
@property(nonatomic, strong) CALayer* oldImageBorderLayer;
@property(nonatomic, strong) CALayer* currentImageBorderLayer;
@property(nonatomic, strong) NSView* dividerView;
@property(nonatomic, strong) CALayer* transparencyCheckerboardLayer;
@property(nonatomic, strong) NSColor* checkerboardColor;
@property(nonatomic, strong) NSProgressIndicator* progressIndicator;
@property(nonatomic, strong) NSTextField* statusTextField;
@property(nonatomic) CGFloat percentage;
@property(nonatomic) NSSize oldImageSize;
@property(nonatomic) NSSize currentImageSize;
@property(nonatomic) NSUInteger loadGeneration;
@property(nonatomic) BOOL isLoadingImages;
@property(nonatomic) BOOL oldHasImageSource;
@property(nonatomic) BOOL currentHasImageSource;
@property(nonatomic) BOOL oldMissingLFS;
@property(nonatomic) BOOL currentMissingLFS;
@property(nonatomic) uint64_t oldExpectedLFSSize;
@property(nonatomic) uint64_t currentExpectedLFSSize;
@end

@implementation GIImageDiffView
- (id)initWithRepository:(GCLiveRepository*)repository {
  self = [super initWithFrame:CGRectZero];
  self.repository = repository;
  _percentage = 0.5;
  [self setupView];
  return self;
}

- (void)setupView {
  self.wantsLayer = true;

  _oldImageBorderLayer = [[CALayer alloc] init];
  _currentImageBorderLayer = [[CALayer alloc] init];
  [self.layer addSublayer:_oldImageBorderLayer];
  [self.layer addSublayer:_currentImageBorderLayer];

  _transparencyCheckerboardLayer = [[CALayer alloc] init];
  NSBundle* bundle = NSBundle.gitUpKitBundle;
  NSImage* patternImage = [bundle imageForResource:@"background_pattern"];
  _checkerboardColor = [NSColor colorWithPatternImage:patternImage];
  _transparencyCheckerboardLayer.backgroundColor = _checkerboardColor.CGColor;
  [self.layer addSublayer:_transparencyCheckerboardLayer];

  _currentImageView = [[NSImageView alloc] init];
  _oldImageView = [[NSImageView alloc] init];
  [self addSubview:_currentImageView];
  [self addSubview:_oldImageView];

  _oldImageMaskLayer = [[CALayer alloc] init];
  _oldImageMaskLayer.backgroundColor = NSColor.blackColor.CGColor;
  _oldImageView.wantsLayer = true;
  _oldImageView.layer.mask = _oldImageMaskLayer;

  _currentImageMaskLayer = [[CALayer alloc] init];
  _currentImageMaskLayer.backgroundColor = NSColor.blackColor.CGColor;
  _currentImageView.wantsLayer = true;
  _currentImageView.layer.mask = _currentImageMaskLayer;

  _dividerView = [[NSView alloc] init];
  [self addSubview:_dividerView];

  _progressIndicator = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 30, 30)];
  _progressIndicator.style = NSProgressIndicatorStyleSpinning;
  [self addSubview:_progressIndicator];
  [_progressIndicator startAnimation:self];
  _progressIndicator.hidden = true;

  _statusTextField = [NSTextField labelWithString:@""];
  _statusTextField.alignment = NSTextAlignmentCenter;
  _statusTextField.font = [NSFont systemFontOfSize:12.0];
  _statusTextField.textColor = NSColor.secondaryLabelColor;
  _statusTextField.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _statusTextField.hidden = YES;
  [self addSubview:_statusTextField];

  _panGestureRecognizer = [[NSPanGestureRecognizer alloc] initWithTarget:self action:@selector(didMoveSplit:)];
  _clickGestureRecognizer = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(didMoveSplit:)];
  [self addGestureRecognizer:_panGestureRecognizer];
  [self addGestureRecognizer:_clickGestureRecognizer];
}

- (void)setDelta:(GCDiffDelta*)delta {
  if (delta != _delta) {
    _delta = delta;
    NSUInteger generation = ++_loadGeneration;
    _isLoadingImages = NO;
    _oldImageView.image = nil;
    _currentImageView.image = nil;
    _oldImageSize = NSZeroSize;
    _currentImageSize = NSZeroSize;
    _oldHasImageSource = NO;
    _currentHasImageSource = NO;
    _oldMissingLFS = NO;
    _currentMissingLFS = NO;
    _oldExpectedLFSSize = 0;
    _currentExpectedLFSSize = 0;

    NSString* currentPath = _delta ? [self resolveCurrentImagePath] : nil;
    NSString* oldPath = _delta ? [self resolveOldImagePath] : nil;
    if (currentPath) {
      _currentHasImageSource = YES;
      _currentImageSize = [self imageSizeWithoutLoadingFromPath:currentPath];
    }
    if (oldPath) {
      _oldHasImageSource = YES;
      _oldImageSize = [self imageSizeWithoutLoadingFromPath:oldPath];
    }

    [self updateStatusMessage];
    if (currentPath || oldPath) {
      _isLoadingImages = YES;
      dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSImage* currentImage = currentPath ? [self generateLimitedSizeImageFromPath:currentPath] : nil;
        NSImage* oldImage = oldPath ? [self generateLimitedSizeImageFromPath:oldPath] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
          if (self.loadGeneration != generation) {
            return;
          }
          self.isLoadingImages = NO;
          self.currentImageView.image = currentImage;
          self.oldImageView.image = oldImage;
          [self setNeedsDisplay:YES];
        });
      });
    }
    self.percentage = 0.5;
  }
}

- (void)setPercentage:(CGFloat)percentage {
  _percentage = percentage;
  [self setNeedsDisplay:true];
}

- (NSString*)_exportBlobImageForSHA1:(NSString*)sha1
                        originalPath:(NSString*)originalPath
                          missingLFS:(BOOL*)missingLFS
                     expectedLFSSize:(uint64_t*)expectedLFSSize {
  NSString* exportPath = [GILaunchServicesLocator.diffTemporaryDirectoryPath stringByAppendingPathComponent:sha1];
  NSString* extension = originalPath.pathExtension;
  if (extension.length > 0) {
    exportPath = [exportPath stringByAppendingPathExtension:extension];
  }
  struct stat fileInfo;
  if ((stat(exportPath.fileSystemRepresentation, &fileInfo) == 0) && S_ISREG(fileInfo.st_mode) && (fileInfo.st_size >= kMinNonPointerCacheFileSize)) {
    return exportPath;
  }
  uint64_t lfsSize = 0;
  GCLFSResolutionStatus status = [self.repository exportBlobWithSHA1:sha1
                                                              toPath:exportPath
                                        resolvingLFSWithExpectedSize:&lfsSize
                                                allowPointerFallback:NO
                                                               error:NULL];
  if (status == kGCLFSResolutionStatus_MissingObject) {
    *missingLFS = YES;
    *expectedLFSSize = lfsSize;
    return nil;
  }
  if ((status == kGCLFSResolutionStatus_NotLFS) || (status == kGCLFSResolutionStatus_Resolved)) {
    return exportPath;
  }
  return nil;
}

- (NSString*)resolveCurrentImagePath {
  if (_delta.change == kGCFileDiffChange_Deleted) {
    return nil;
  }

  GCDiffType diffType = _delta.diff.type;
  BOOL isWorkingDirectorySide = (_delta.change == kGCFileDiffChange_Untracked) ||
                                (diffType == kGCDiffType_WorkingDirectoryWithCommit) ||
                                (diffType == kGCDiffType_WorkingDirectoryWithIndex);
  if (isWorkingDirectorySide) {
    NSString* relativePath = _delta.newFile ? _delta.newFile.path : _delta.canonicalPath;
    NSString* resolvedPath = nil;
    uint64_t expectedSize = 0;
    GCLFSResolutionStatus status = [self.repository resolveWorkingDirectoryFile:relativePath
                                                                exportDirectory:GILaunchServicesLocator.diffTemporaryDirectoryPath
                                                                   resolvedPath:&resolvedPath
                                                                expectedLFSSize:&expectedSize
                                                                          error:NULL];
    if (status == kGCLFSResolutionStatus_MissingObject) {
      _currentMissingLFS = YES;
      _currentExpectedLFSSize = expectedSize;
      return nil;
    }
    if ((status == kGCLFSResolutionStatus_NotLFS) || (status == kGCLFSResolutionStatus_Resolved)) {
      return resolvedPath;
    }
  }

  if (_delta.newFile.SHA1 != nil) {
    return [self _exportBlobImageForSHA1:_delta.newFile.SHA1
                            originalPath:_delta.newFile.path
                              missingLFS:&_currentMissingLFS
                         expectedLFSSize:&_currentExpectedLFSSize];
  }
  return nil;
}

- (NSString*)resolveOldImagePath {
  if ((_delta.change == kGCFileDiffChange_Added) || (_delta.change == kGCFileDiffChange_Untracked) || (_delta.oldFile.SHA1 == nil)) {
    return nil;
  }
  return [self _exportBlobImageForSHA1:_delta.oldFile.SHA1
                          originalPath:_delta.oldFile.path
                            missingLFS:&_oldMissingLFS
                       expectedLFSSize:&_oldExpectedLFSSize];
}

- (BOOL)hasAnyAvailableImage {
  return _oldHasImageSource || _currentHasImageSource;
}

- (NSString*)_formattedByteCount:(uint64_t)byteCount {
  int64_t clampedBytes = (byteCount > (uint64_t)INT64_MAX) ? INT64_MAX : (int64_t)byteCount;
  return [NSByteCountFormatter stringFromByteCount:clampedBytes countStyle:NSByteCountFormatterCountStyleFile];
}

- (void)updateStatusMessage {
  NSString* message = nil;
  if (_oldMissingLFS && _currentMissingLFS) {
    message = [NSString stringWithFormat:NSLocalizedString(@"Git LFS image is not cached locally (%@ ▶ %@)", nil),
                                         [self _formattedByteCount:_oldExpectedLFSSize],
                                         [self _formattedByteCount:_currentExpectedLFSSize]];
  } else if (_oldMissingLFS && !_currentHasImageSource) {
    message = [NSString stringWithFormat:NSLocalizedString(@"Git LFS image is not cached locally (%@)", nil),
                                         [self _formattedByteCount:_oldExpectedLFSSize]];
  } else if (_currentMissingLFS && !_oldHasImageSource) {
    message = [NSString stringWithFormat:NSLocalizedString(@"Git LFS image is not cached locally (%@)", nil),
                                         [self _formattedByteCount:_currentExpectedLFSSize]];
  } else if (_oldMissingLFS && _currentHasImageSource) {
    message = [NSString stringWithFormat:NSLocalizedString(@"Previous version is not cached in local Git LFS (%@)", nil),
                                         [self _formattedByteCount:_oldExpectedLFSSize]];
  } else if (_currentMissingLFS && _oldHasImageSource) {
    message = [NSString stringWithFormat:NSLocalizedString(@"Current version is not cached in local Git LFS (%@)", nil),
                                         [self _formattedByteCount:_currentExpectedLFSSize]];
  }
  _statusTextField.stringValue = message ?: @"";
  _statusTextField.hidden = (message == nil);
}

- (NSSize)imageSizeWithoutLoadingFromPath:(NSString*)path {
  NSURL* imageFileURL = [NSURL fileURLWithPath:path];
  CFStringRef fileUTI = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, (__bridge CFStringRef)path.pathExtension, NULL);
  BOOL isPDF = fileUTI ? [(__bridge NSString*)fileUTI isEqualToString:@"com.adobe.pdf"] : NO;
  if (fileUTI) {
    CFRelease(fileUTI);
  }

  CGFloat width = 0.0f;
  CGFloat height = 0.0f;

  if (isPDF) {
    CGPDFDocumentRef document = CGPDFDocumentCreateWithURL((CFURLRef)imageFileURL);
    if (document) {
      CGPDFPageRef page = CGPDFDocumentGetPage(document, 1);
      if (page) {
        CGRect mediaBox = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
        width = mediaBox.size.width;
        height = mediaBox.size.height;
      }
      CGPDFDocumentRelease(document);
    }
  } else {
    CGImageSourceRef imageSource = CGImageSourceCreateWithURL((CFURLRef)imageFileURL, NULL);
    if (imageSource != NULL) {
      CFDictionaryRef imageProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, NULL);
      CFRelease(imageSource);

      if (imageProperties != NULL) {
        CFNumberRef widthNum = CFDictionaryGetValue(imageProperties, kCGImagePropertyPixelWidth);
        if (widthNum != NULL) {
          CFNumberGetValue(widthNum, kCFNumberCGFloatType, &width);
        }
        CFNumberRef heightNum = CFDictionaryGetValue(imageProperties, kCGImagePropertyPixelHeight);
        if (heightNum != NULL) {
          CFNumberGetValue(heightNum, kCFNumberCGFloatType, &height);
        }
        CFNumberRef orientationNum = CFDictionaryGetValue(imageProperties, kCGImagePropertyOrientation);
        if (orientationNum != NULL) {
          int orientation;
          CFNumberGetValue(orientationNum, kCFNumberIntType, &orientation);
          if (orientation > 4) {
            CGFloat temp = width;
            width = height;
            height = temp;
          }
        }
        CFRelease(imageProperties);
      }
    }
  }

  if ((width <= 0.0f) || (height <= 0.0f)) {
    NSImageRep* imageRep = [NSImageRep imageRepWithContentsOfFile:path];
    if (imageRep && (imageRep.size.width > 0.0) && (imageRep.size.height > 0.0)) {
      width = imageRep.size.width;
      height = imageRep.size.height;
    }
  }

  return NSMakeSize(width, height);
}

- (NSImage*)generateLimitedSizeImageFromPath:(NSString*)path {
  CGImageSourceRef imageSource = CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path], NULL);
  if (!imageSource) {
    return [[NSImage alloc] initWithContentsOfFile:path];
  }

  CFDictionaryRef options = (CFDictionaryRef)CFBridgingRetain(@{
    (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
    (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
    (id)kCGImageSourceThumbnailMaxPixelSize : @(kMaxImageDimension)
  });
  CGImageRef image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options);
  NSImage* convertedImage = nil;
  if (image) {
    convertedImage = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
  } else {
    convertedImage = [[NSImage alloc] initWithContentsOfFile:path];
  }
  CFRelease(options);
  CFRelease(imageSource);

  return convertedImage;
}

- (CGFloat)desiredHeightForWidth:(CGFloat)width {
  if (![self hasAnyAvailableImage] && !_statusTextField.hidden) {
    return kMissingOnlyHeight;
  }
  CGFloat statusHeight = _statusTextField.hidden ? 0 : kStatusBannerHeight;
  return [self desiredImageFrame:width].size.height + 2 * kImageInset + statusHeight;
}

- (void)drawRect:(NSRect)dirtyRect {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [self updateColors];
  [self updateFrames];
  _progressIndicator.hidden = !_isLoadingImages;
  [CATransaction commit];
}

- (void)updateColors {
  _oldImageBorderLayer.backgroundColor = NSColor.gitUpDiffDeletedTextHighlightColor.CGColor;
  _currentImageBorderLayer.backgroundColor = NSColor.gitUpDiffAddedTextHighlightColor.CGColor;
  _dividerView.layer.backgroundColor = NSColor.gitUpDiffModifiedBackgroundColor.CGColor;
  _transparencyCheckerboardLayer.backgroundColor = _checkerboardColor.CGColor;
}

- (void)updateFrames {
  CGFloat labelWidth = MAX(0, self.bounds.size.width - 2 * kImageInset);
  if (![self hasAnyAvailableImage] && !_statusTextField.hidden) {
    _transparencyCheckerboardLayer.hidden = YES;
    _oldImageBorderLayer.hidden = YES;
    _currentImageBorderLayer.hidden = YES;
    _dividerView.hidden = YES;
    _oldImageView.hidden = YES;
    _currentImageView.hidden = YES;
    CGFloat labelHeight = 18;
    _statusTextField.frame = CGRectMake(kImageInset,
                                        floor((self.bounds.size.height - labelHeight) / 2),
                                        labelWidth,
                                        labelHeight);
    return;
  }

  _transparencyCheckerboardLayer.hidden = NO;
  if (!_statusTextField.hidden) {
    _statusTextField.frame = CGRectMake(kImageInset, 4, labelWidth, 18);
  }

  CGRect fittedImageFrame = [self fittedImageFrame];
  _progressIndicator.frame = CGRectMake(
      fittedImageFrame.origin.x + (fittedImageFrame.size.width - _progressIndicator.frame.size.width) / 2,
      fittedImageFrame.origin.y + (fittedImageFrame.size.height - _progressIndicator.frame.size.height) / 2,
      _progressIndicator.frame.size.width,
      _progressIndicator.frame.size.height);
  _transparencyCheckerboardLayer.frame = fittedImageFrame;
  _currentImageView.frame = fittedImageFrame;
  if (_oldImageView.image != nil && _currentImageView.image != nil) {
    _oldImageView.frame = fittedImageFrame;
    _oldImageView.hidden = NO;
    _currentImageView.hidden = NO;
    _oldImageBorderLayer.hidden = NO;
    _currentImageBorderLayer.hidden = NO;
    _dividerView.hidden = NO;
    CGFloat dividerOffset = fittedImageFrame.size.width * _percentage;
    _oldImageMaskLayer.frame = CGRectMake(0,
                                          0,
                                          dividerOffset,
                                          fittedImageFrame.size.height);
    _currentImageMaskLayer.frame = CGRectMake(dividerOffset,
                                              0,
                                              fittedImageFrame.size.width * (1 - _percentage),
                                              fittedImageFrame.size.height);
    _oldImageBorderLayer.frame = CGRectMake(fittedImageFrame.origin.x - kBorderWidth,
                                            fittedImageFrame.origin.y - kBorderWidth,
                                            dividerOffset + kBorderWidth,
                                            fittedImageFrame.size.height + 2 * kBorderWidth);
    _currentImageBorderLayer.frame = CGRectMake(fittedImageFrame.origin.x + dividerOffset,
                                                fittedImageFrame.origin.y - kBorderWidth,
                                                fittedImageFrame.size.width * (1 - _percentage) + kBorderWidth,
                                                fittedImageFrame.size.height + 2 * kBorderWidth);
    _dividerView.frame = CGRectMake(fittedImageFrame.origin.x + dividerOffset - kDividerWidth / 2,
                                    fittedImageFrame.origin.y - kBorderWidth,
                                    kDividerWidth,
                                    fittedImageFrame.size.height + 2 * kBorderWidth);
  } else if (_oldImageView.image != nil) {
    _oldImageView.hidden = NO;
    _currentImageView.hidden = YES;
    _oldImageBorderLayer.hidden = NO;
    _currentImageBorderLayer.hidden = YES;
    _dividerView.hidden = YES;
    _oldImageView.frame = fittedImageFrame;
    _oldImageMaskLayer.frame = CGRectMake(0,
                                          0,
                                          fittedImageFrame.size.width,
                                          fittedImageFrame.size.height);
    _oldImageBorderLayer.frame = CGRectMake(fittedImageFrame.origin.x - kBorderWidth,
                                            fittedImageFrame.origin.y - kBorderWidth,
                                            fittedImageFrame.size.width + 2 * kBorderWidth,
                                            fittedImageFrame.size.height + 2 * kBorderWidth);
  } else if (_currentImageView.image != nil) {
    _oldImageView.hidden = YES;
    _currentImageView.hidden = NO;
    _oldImageBorderLayer.hidden = YES;
    _currentImageBorderLayer.hidden = NO;
    _dividerView.hidden = YES;
    _currentImageMaskLayer.frame = CGRectMake(0,
                                              0,
                                              fittedImageFrame.size.width,
                                              fittedImageFrame.size.height);
    _currentImageBorderLayer.frame = CGRectMake(fittedImageFrame.origin.x - kBorderWidth,
                                                fittedImageFrame.origin.y - kBorderWidth,
                                                fittedImageFrame.size.width + 2 * kBorderWidth,
                                                fittedImageFrame.size.height + 2 * kBorderWidth);
  } else {
    _oldImageView.hidden = YES;
    _currentImageView.hidden = YES;
    _oldImageBorderLayer.hidden = YES;
    _currentImageBorderLayer.hidden = YES;
    _dividerView.hidden = YES;
  }
}

- (CGRect)desiredImageFrame:(CGFloat)width {
  CGFloat maxContentWidth = MAX(1, width - 2 * kImageInset);
  CGSize originalImageSize = [self originalDiffImageSize];
  CGFloat adjustedImageWidth = originalImageSize.width;
  CGFloat adjustedImageHeight = originalImageSize.height;

  if (adjustedImageWidth < CGFLOAT_EPSILON) {
    adjustedImageWidth = 200;
  }
  if (adjustedImageHeight < CGFLOAT_EPSILON) {
    adjustedImageHeight = 200;
  }

  CGFloat scaledImageWidth = MIN(adjustedImageWidth, maxContentWidth);
  CGFloat scaledImageHeight = adjustedImageHeight * scaledImageWidth / adjustedImageWidth;

  CGFloat x = (width - scaledImageWidth) / 2;
  return CGRectMake(x, self.bounds.size.height - scaledImageHeight - kImageInset, scaledImageWidth, scaledImageHeight);
}

- (CGRect)fittedImageFrame {
  CGFloat statusHeight = _statusTextField.hidden ? 0 : kStatusBannerHeight;
  CGFloat maxContentWidth = MAX(1, self.frame.size.width - 2 * kImageInset);
  CGFloat maxContentHeight = MAX(1, self.frame.size.height - 2 * kImageInset - statusHeight);
  CGSize originalImageSize = [self originalDiffImageSize];
  CGFloat adjustedImageWidth = originalImageSize.width;
  CGFloat adjustedImageHeight = originalImageSize.height;

  if (adjustedImageWidth < CGFLOAT_EPSILON) {
    adjustedImageWidth = 200;
  }
  if (adjustedImageHeight < CGFLOAT_EPSILON) {
    adjustedImageHeight = 200;
  }

  CGFloat scaledImageWidth = MIN(adjustedImageWidth, maxContentWidth);
  CGFloat scaledImageHeight = MIN(adjustedImageHeight, maxContentHeight);
  CGFloat widthScalingFactor = scaledImageWidth / adjustedImageWidth;
  CGFloat heightScalingFactor = scaledImageHeight / adjustedImageHeight;
  CGFloat minimumScalingFactor = MIN(widthScalingFactor, heightScalingFactor);

  CGFloat actualImageWidth = adjustedImageWidth * minimumScalingFactor;
  CGFloat actualImageHeight = adjustedImageHeight * minimumScalingFactor;

  return CGRectMake((self.frame.size.width - actualImageWidth) / 2,
                    self.bounds.size.height - actualImageHeight - kImageInset,
                    actualImageWidth,
                    actualImageHeight);
}

- (NSSize)originalDiffImageSize {
  CGFloat maxHeight = MAX(_currentImageSize.height, _oldImageSize.height);
  CGFloat maxWidth = MAX(_currentImageSize.width, _oldImageSize.width);
  return NSMakeSize(maxWidth, maxHeight);
}

- (void)didMoveSplit:(NSGestureRecognizer*)gestureRecognizer {
  if (!_oldHasImageSource || !_currentHasImageSource) {
    return;
  }
  CGRect imageFrame = [self fittedImageFrame];
  CGFloat unboundPercentage = ([gestureRecognizer locationInView:self].x - imageFrame.origin.x) / imageFrame.size.width;
  self.percentage = MIN(1, MAX(0, unboundPercentage));
}
@end
