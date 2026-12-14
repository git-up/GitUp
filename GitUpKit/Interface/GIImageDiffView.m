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
#define kMaxGitLFSPointerSize 1024

static NSString* _CachedNonPointerBlobPath(NSString* tempDirectory, NSString* sha1, NSString* originalPath, NSString** outExportPath) {
  if (tempDirectory.length == 0) {
    if (outExportPath) {
      *outExportPath = nil;
    }
    return nil;
  }
  NSString* exportPath = [tempDirectory stringByAppendingPathComponent:sha1];
  NSString* extension = originalPath.pathExtension;
  if (extension.length > 0) {
    exportPath = [exportPath stringByAppendingPathExtension:extension];
  }
  if (outExportPath) {
    *outExportPath = exportPath;
  }
  struct stat fileInfo;
  if ((stat(exportPath.fileSystemRepresentation, &fileInfo) == 0) && S_ISREG(fileInfo.st_mode) && (fileInfo.st_size >= kMaxGitLFSPointerSize)) {
    return exportPath;
  }
  return nil;
}

static NSString* _ResolveWorkingDirectoryImagePath(GCRepository* (^getRepository)(void),
                                                   NSString* workingDirectoryPath,
                                                   NSString* relativePath,
                                                   BOOL* outMissingLFS,
                                                   uint64_t* outExpectedLFSSize) {
  if ((workingDirectoryPath.length == 0) || (relativePath.length == 0)) {
    return nil;
  }
  NSString* fullPath = [workingDirectoryPath stringByAppendingPathComponent:relativePath];
  struct stat fileInfo;
  if ((stat(fullPath.fileSystemRepresentation, &fileInfo) != 0) || !S_ISREG(fileInfo.st_mode)) {
    return nil;
  }
  if ((fileInfo.st_size == 0) || (fileInfo.st_size >= kMaxGitLFSPointerSize)) {
    return fullPath;
  }
  NSString* resolvedPath = nil;
  uint64_t expectedSize = 0;
  GCLFSResolutionStatus status = [getRepository() resolveWorkingDirectoryFile:relativePath
                                                              exportDirectory:nil
                                                                 resolvedPath:&resolvedPath
                                                              expectedLFSSize:&expectedSize
                                                                        error:NULL];
  if (status == kGCLFSResolutionStatus_MissingObject) {
    *outMissingLFS = YES;
    *outExpectedLFSSize = expectedSize;
    return nil;
  }
  if ((status == kGCLFSResolutionStatus_NotLFS) || (status == kGCLFSResolutionStatus_Resolved)) {
    return resolvedPath;
  }
  return nil;
}

static NSString* _ResolveBlobImagePath(GCRepository* (^getRepository)(void),
                                       NSString* tempDirectory,
                                       NSString* sha1,
                                       NSString* originalPath,
                                       BOOL* outMissingLFS,
                                       uint64_t* outExpectedLFSSize) {
  NSString* exportPath = nil;
  NSString* cachedPath = _CachedNonPointerBlobPath(tempDirectory, sha1, originalPath, &exportPath);
  if (cachedPath) {
    return cachedPath;
  }
  NSString* resolvedPath = nil;
  uint64_t expectedSize = 0;
  GCLFSResolutionStatus status = [getRepository() resolveBlobWithSHA1:sha1
                                                           exportPath:exportPath
                                                         resolvedPath:&resolvedPath
                                                      expectedLFSSize:&expectedSize
                                                                error:NULL];
  if (status == kGCLFSResolutionStatus_MissingObject) {
    *outMissingLFS = YES;
    *outExpectedLFSSize = expectedSize;
    return nil;
  }
  if ((status == kGCLFSResolutionStatus_NotLFS) || (status == kGCLFSResolutionStatus_Resolved)) {
    return resolvedPath;
  }
  return nil;
}

static CFStringRef _CopyImageUTIForPathExtension(NSString* pathExtension) {
  if (pathExtension.length == 0) {
    return NULL;
  }
  return UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, (__bridge CFStringRef)pathExtension, NULL);
}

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
@property(nonatomic, strong) NSOperation* loadOperation;
@property(nonatomic) BOOL hasCompletedLoading;
@property(nonatomic) BOOL isLoadingImages;
@property(nonatomic) BOOL oldHasImageSource;
@property(nonatomic) BOOL currentHasImageSource;
@property(nonatomic) BOOL oldMissingLFS;
@property(nonatomic) BOOL currentMissingLFS;
@property(nonatomic) uint64_t oldExpectedLFSSize;
@property(nonatomic) uint64_t currentExpectedLFSSize;
@end

@implementation GIImageDiffView

+ (NSOperationQueue*)_imageLoadingQueue {
  static NSOperationQueue* queue = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    queue = [[NSOperationQueue alloc] init];
    queue.name = @"co.gitup.image-diff-loader";
    queue.maxConcurrentOperationCount = 2;
    queue.qualityOfService = NSQualityOfServiceUserInitiated;
  });
  return queue;
}

- (id)initWithRepository:(GCLiveRepository*)repository {
  self = [super initWithFrame:CGRectZero];
  self.repository = repository;
  _percentage = 0.5;
  [self setupView];
  return self;
}

- (void)dealloc {
  [_loadOperation cancel];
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
    [_loadOperation cancel];
    _loadOperation = nil;
    ++_loadGeneration;
    _hasCompletedLoading = NO;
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

    [self updateStatusMessage];
    self.percentage = 0.5;
    if (_delta && self.superview) {
      [self _startLoadingIfNeeded];
    }
  }
}

- (void)viewDidMoveToSuperview {
  [super viewDidMoveToSuperview];
  if (self.superview) {
    [self _startLoadingIfNeeded];
  } else if (!_hasCompletedLoading && _loadOperation) {
    [_loadOperation cancel];
    _loadOperation = nil;
    ++_loadGeneration;
    _isLoadingImages = NO;
  }
}

- (void)_startLoadingIfNeeded {
  if (!_delta || _hasCompletedLoading || _loadOperation) {
    return;
  }

  NSUInteger generation = _loadGeneration;
  NSString* repositoryPath = self.repository.repositoryPath;
  NSString* workingDirectoryPath = self.repository.workingDirectoryPath;
  NSString* diffTemporaryDirectoryPath = GILaunchServicesLocator.diffTemporaryDirectoryPath;
  GCFileDiffChange change = _delta.change;
  GCDiffType diffType = _delta.diff.type;
  NSString* canonicalPath = _delta.canonicalPath;
  NSString* newFilePath = _delta.newFile.path;
  NSString* newFileSHA1 = _delta.newFile.SHA1;
  NSString* oldFilePath = _delta.oldFile.path;
  NSString* oldFileSHA1 = _delta.oldFile.SHA1;

  _isLoadingImages = YES;
  [self setNeedsDisplay:YES];

  __weak typeof(self) weakSelf = self;
  NSBlockOperation* operation = [[NSBlockOperation alloc] init];
  __weak NSBlockOperation* weakOperation = operation;
  [operation addExecutionBlock:^{
    @autoreleasepool {
      if (weakOperation.isCancelled) {
        return;
      }

      __block GCRepository* backgroundRepository = nil;
      GCRepository* (^getBackgroundRepository)(void) = ^GCRepository* {
        if (!backgroundRepository && (repositoryPath.length > 0)) {
          backgroundRepository = [[GCRepository alloc] initWithExistingLocalRepository:repositoryPath error:NULL];
        }
        return backgroundRepository;
      };

      NSString* currentPath = nil;
      NSString* currentExtension = nil;
      BOOL currentMissingLFS = NO;
      uint64_t currentExpectedLFSSize = 0;

      if (change != kGCFileDiffChange_Deleted) {
        BOOL isWorkingDirectorySide = (change == kGCFileDiffChange_Untracked) ||
                                      (diffType == kGCDiffType_WorkingDirectoryWithCommit) ||
                                      (diffType == kGCDiffType_WorkingDirectoryWithIndex);
        if (isWorkingDirectorySide) {
          NSString* relativePath = newFilePath ?: canonicalPath;
          currentExtension = relativePath.pathExtension;
          currentPath = _ResolveWorkingDirectoryImagePath(getBackgroundRepository,
                                                          workingDirectoryPath,
                                                          relativePath,
                                                          &currentMissingLFS,
                                                          &currentExpectedLFSSize);
        }

        if (!currentPath && !currentMissingLFS && (newFileSHA1 != nil)) {
          currentExtension = newFilePath.pathExtension;
          currentPath = _ResolveBlobImagePath(getBackgroundRepository,
                                              diffTemporaryDirectoryPath,
                                              newFileSHA1,
                                              newFilePath,
                                              &currentMissingLFS,
                                              &currentExpectedLFSSize);
        }
      }

      if (weakOperation.isCancelled) {
        backgroundRepository = nil;
        return;
      }

      NSString* oldPath = nil;
      NSString* oldExtension = nil;
      BOOL oldMissingLFS = NO;
      uint64_t oldExpectedLFSSize = 0;

      if ((change != kGCFileDiffChange_Added) && (change != kGCFileDiffChange_Untracked) && (oldFileSHA1 != nil)) {
        oldExtension = oldFilePath.pathExtension;
        oldPath = _ResolveBlobImagePath(getBackgroundRepository,
                                        diffTemporaryDirectoryPath,
                                        oldFileSHA1,
                                        oldFilePath,
                                        &oldMissingLFS,
                                        &oldExpectedLFSSize);
      }

      backgroundRepository = nil;

      if (weakOperation.isCancelled) {
        return;
      }

      NSSize currentImageSize = currentPath ? [GIImageDiffView _imageSizeFromPath:currentPath pathExtension:currentExtension] : NSZeroSize;
      NSImage* currentImage = currentPath ? [GIImageDiffView _generateLimitedSizeImageFromPath:currentPath pathExtension:currentExtension] : nil;

      if (weakOperation.isCancelled) {
        return;
      }

      NSSize oldImageSize = oldPath ? [GIImageDiffView _imageSizeFromPath:oldPath pathExtension:oldExtension] : NSZeroSize;
      NSImage* oldImage = oldPath ? [GIImageDiffView _generateLimitedSizeImageFromPath:oldPath pathExtension:oldExtension] : nil;

      if (weakOperation.isCancelled) {
        return;
      }

      BOOL currentHasImageSource = (currentPath != nil);
      BOOL oldHasImageSource = (oldPath != nil);

      dispatch_async(dispatch_get_main_queue(), ^{
        GIImageDiffView* strongSelf = weakSelf;
        if (!strongSelf || (strongSelf.loadGeneration != generation)) {
          return;
        }
        BOOL previousStatusHidden = strongSelf.statusTextField.hidden;
        BOOL previousHasAnyImage = [strongSelf hasAnyAvailableImage];
        NSSize previousOriginalSize = [strongSelf originalDiffImageSize];

        strongSelf.loadOperation = nil;
        strongSelf.hasCompletedLoading = YES;
        strongSelf.isLoadingImages = NO;
        strongSelf.currentHasImageSource = currentHasImageSource;
        strongSelf.oldHasImageSource = oldHasImageSource;
        strongSelf.currentImageSize = currentImageSize;
        strongSelf.oldImageSize = oldImageSize;
        strongSelf.currentMissingLFS = currentMissingLFS;
        strongSelf.oldMissingLFS = oldMissingLFS;
        strongSelf.currentExpectedLFSSize = currentExpectedLFSSize;
        strongSelf.oldExpectedLFSSize = oldExpectedLFSSize;
        strongSelf.currentImageView.image = currentImage;
        strongSelf.oldImageView.image = oldImage;

        [strongSelf updateStatusMessage];
        [strongSelf setNeedsDisplay:YES];

        BOOL layoutChanged = (previousStatusHidden != strongSelf.statusTextField.hidden) ||
                             (previousHasAnyImage != [strongSelf hasAnyAvailableImage]) ||
                             !NSEqualSizes(previousOriginalSize, [strongSelf originalDiffImageSize]);
        if (layoutChanged && [strongSelf.delegate respondsToSelector:@selector(imageDiffViewDidUpdateLayout:)]) {
          [strongSelf.delegate imageDiffViewDidUpdateLayout:strongSelf];
        }
      });
    }
  }];
  _loadOperation = operation;
  [[GIImageDiffView _imageLoadingQueue] addOperation:operation];
}

- (void)setPercentage:(CGFloat)percentage {
  _percentage = percentage;
  [self setNeedsDisplay:true];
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

+ (NSSize)_imageSizeFromPath:(NSString*)path pathExtension:(NSString*)pathExtension {
  NSURL* imageFileURL = [NSURL fileURLWithPath:path];
  NSString* effectiveExtension = pathExtension.length > 0 ? pathExtension : path.pathExtension;
  CFStringRef fileUTI = _CopyImageUTIForPathExtension(effectiveExtension);
  BOOL isPDF = fileUTI ? [(__bridge NSString*)fileUTI isEqualToString:@"com.adobe.pdf"] : NO;
  NSDictionary* sourceOptions = fileUTI ? @{(id)kCGImageSourceTypeIdentifierHint : (__bridge NSString*)fileUTI} : nil;

  CGFloat width = 0.0f;
  CGFloat height = 0.0f;

  if (isPDF) {
    CGPDFDocumentRef document = CGPDFDocumentCreateWithURL((__bridge CFURLRef)imageFileURL);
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
    CGImageSourceRef imageSource = CGImageSourceCreateWithURL((__bridge CFURLRef)imageFileURL, (__bridge CFDictionaryRef)sourceOptions);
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
    NSImageRep* imageRep = path.pathExtension.length > 0 ? [NSImageRep imageRepWithContentsOfFile:path] : nil;
    if (!imageRep) {
      NSData* data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
      if (data.length > 0) {
        Class repClass = fileUTI ? [NSImageRep imageRepClassForType:(__bridge NSString*)fileUTI] : Nil;
        if (repClass && [repClass respondsToSelector:@selector(imageRepWithData:)]) {
          imageRep = [repClass imageRepWithData:data];
        }
        if (!imageRep) {
          NSImage* fallbackImage = [[NSImage alloc] initWithData:data];
          if ((fallbackImage.size.width > 0.0) && (fallbackImage.size.height > 0.0)) {
            width = fallbackImage.size.width;
            height = fallbackImage.size.height;
          }
        }
      }
    }
    if (imageRep && (imageRep.size.width > 0.0) && (imageRep.size.height > 0.0)) {
      width = imageRep.size.width;
      height = imageRep.size.height;
    }
  }

  if (fileUTI) {
    CFRelease(fileUTI);
  }

  return NSMakeSize(width, height);
}

+ (NSImage*)_generateLimitedSizeImageFromPath:(NSString*)path pathExtension:(NSString*)pathExtension {
  NSString* effectiveExtension = pathExtension.length > 0 ? pathExtension : path.pathExtension;
  CFStringRef fileUTI = _CopyImageUTIForPathExtension(effectiveExtension);
  NSDictionary* sourceOptions = fileUTI ? @{(id)kCGImageSourceTypeIdentifierHint : (__bridge NSString*)fileUTI} : nil;
  CGImageSourceRef imageSource = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFDictionaryRef)sourceOptions);
  if (fileUTI) {
    CFRelease(fileUTI);
  }

  NSImage* convertedImage = nil;
  if (imageSource) {
    NSDictionary* thumbnailOptions = @{
      (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
      (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
      (id)kCGImageSourceThumbnailMaxPixelSize : @(kMaxImageDimension)
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, (__bridge CFDictionaryRef)thumbnailOptions);
    if (image) {
      convertedImage = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
      CGImageRelease(image);
    }
    CFRelease(imageSource);
  }

  if (!convertedImage) {
    if (path.pathExtension.length > 0) {
      convertedImage = [[NSImage alloc] initWithContentsOfFile:path];
    }
    if (!convertedImage) {
      NSData* data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
      if (data.length > 0) {
        convertedImage = [[NSImage alloc] initWithData:data];
      }
    }
  }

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
