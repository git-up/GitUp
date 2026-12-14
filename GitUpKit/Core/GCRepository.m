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

#import <TargetConditionals.h>
#import <copyfile.h>
#import <pthread.h>
#import <sys/clonefile.h>
#import <sys/stat.h>
#if !TARGET_OS_IPHONE
#import <git2/sys/filter.h>
#endif

#import "GCPrivate.h"

#define kMaxGitLFSPointerSize 1024

#if !TARGET_OS_IPHONE
static NSString* _gitLFSExecutablePath = nil;

static BOOL _IsExecutableRegularFile(const char* path) {
  struct stat info;
  if (!path || (stat(path, &info) != 0) || S_ISDIR(info.st_mode)) {
    return NO;
  }
  return (access(path, X_OK) == 0);
}

static NSString* _FindGitLFSExecutablePath(void) {
  static const char* const kCandidatePaths[] = {
      "/opt/homebrew/bin/git-lfs",
      "/usr/local/bin/git-lfs",
      "/opt/local/bin/git-lfs",
      "/sw/bin/git-lfs"};
  for (size_t i = 0; i < sizeof(kCandidatePaths) / sizeof(kCandidatePaths[0]); ++i) {
    if (_IsExecutableRegularFile(kCandidatePaths[i])) {
      return [NSString stringWithUTF8String:kCandidatePaths[i]];
    }
  }
  const char* envPath = getenv("PATH");
  if (envPath && envPath[0]) {
    NSArray<NSString*>* directories = [[NSString stringWithUTF8String:envPath] componentsSeparatedByString:@":"];
    for (NSString* directory in directories) {
      if (directory.length == 0) {
        continue;
      }
      NSString* candidate = [directory stringByAppendingPathComponent:@"git-lfs"];
      if (_IsExecutableRegularFile(candidate.fileSystemRepresentation)) {
        return candidate;
      }
    }
  }
  return nil;
}
#endif

static inline BOOL _IsDirectoryWritable(const char* path) {
  int status = access(path, W_OK);
  if (status == 0) {
    return YES;
  }
  XLOG_DEBUG_CHECK(errno == EACCES);
  return NO;
}

static inline NSString* _MakeDirectoryPath(const char* path) {
  if (!path) {
    return nil;
  }
  size_t length = strlen(path);
  if (length && (path[length - 1] == '/')) {
    --length;
  }
  if (!length) {
    XLOG_DEBUG_UNREACHABLE();
    return nil;
  }
  return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:path length:length];
}

static BOOL _IsValidLFSPointerKeyChar(char c) {
  return ((c >= 'a') && (c <= 'z')) || ((c >= '0') && (c <= '9')) || (c == '.') || (c == '-');
}

static BOOL _IsLowercaseHexChar(char c) {
  return ((c >= '0') && (c <= '9')) || ((c >= 'a') && (c <= 'f'));
}

static BOOL _ParseGitLFSPointer(const void* bytes, size_t length, NSString** outOID, uint64_t* outSize) {
  if (!bytes || (length < 40) || (length >= kMaxGitLFSPointerSize)) {
    return NO;
  }
  const char* ptr = (const char*)bytes;
  if ((memcmp(ptr, "version ", 8) != 0) || (memchr(ptr, '\0', length) != NULL)) {
    return NO;
  }

  BOOL hasValidVersion = NO;
  BOOL hasValidSize = NO;
  uint64_t parsedSize = 0;
  NSString* parsedOID = nil;

  size_t lineStart = 0;
  NSUInteger lineIndex = 0;
  while (lineStart < length) {
    size_t lineEnd = lineStart;
    while ((lineEnd < length) && (ptr[lineEnd] != '\n')) {
      ++lineEnd;
    }
    size_t contentEnd = lineEnd;
    if ((contentEnd > lineStart) && (ptr[contentEnd - 1] == '\r')) {
      --contentEnd;
    }
    size_t lineLength = contentEnd - lineStart;
    const char* line = ptr + lineStart;

    if (lineLength == 0) {
      return NO;
    }

    const char* space = (const char*)memchr(line, ' ', lineLength);
    if (!space || (space == line)) {
      return NO;
    }
    size_t keyLength = (size_t)(space - line);
    for (size_t i = 0; i < keyLength; ++i) {
      if (!_IsValidLFSPointerKeyChar(line[i])) {
        return NO;
      }
    }
    const char* value = space + 1;
    size_t valueLength = lineLength - keyLength - 1;
    if (valueLength == 0) {
      return NO;
    }

    if (lineIndex == 0) {
      static const char* const kSpecV1 = "https://git-lfs.github.com/spec/v1";
      static const char* const kHawserV1 = "https://hawser.github.com/spec/v1";
      if ((keyLength == 7) && (memcmp(line, "version", 7) == 0) &&
          (((valueLength == strlen(kSpecV1)) && (memcmp(value, kSpecV1, valueLength) == 0)) ||
           ((valueLength == strlen(kHawserV1)) && (memcmp(value, kHawserV1, valueLength) == 0)))) {
        hasValidVersion = YES;
      } else {
        return NO;
      }
    } else if ((keyLength == 3) && (memcmp(line, "oid", 3) == 0)) {
      if (parsedOID || (valueLength != 71) || (memcmp(value, "sha256:", 7) != 0)) {
        return NO;
      }
      const char* hex = value + 7;
      for (size_t i = 0; i < 64; ++i) {
        if (!_IsLowercaseHexChar(hex[i])) {
          return NO;
        }
      }
      parsedOID = [[NSString alloc] initWithBytes:hex length:64 encoding:NSASCIIStringEncoding];
    } else if ((keyLength == 4) && (memcmp(line, "size", 4) == 0)) {
      if (hasValidSize || (valueLength > 20)) {
        return NO;
      }
      uint64_t sizeAccumulator = 0;
      for (size_t i = 0; i < valueLength; ++i) {
        char c = value[i];
        if ((c < '0') || (c > '9')) {
          return NO;
        }
        uint64_t digit = (uint64_t)(c - '0');
        if (sizeAccumulator > (UINT64_MAX - digit) / 10) {
          return NO;
        }
        sizeAccumulator = sizeAccumulator * 10 + digit;
      }
      parsedSize = sizeAccumulator;
      hasValidSize = YES;
    }
    ++lineIndex;

    lineStart = lineEnd + 1;
  }

  if (!hasValidVersion || !parsedOID || !hasValidSize) {
    return NO;
  }
  if (outOID) {
    *outOID = parsedOID;
  }
  if (outSize) {
    *outSize = parsedSize;
  }
  return YES;
}

static BOOL _WriteBytesToFileAtPath(const void* bytes, size_t length, NSString* path, NSError** error) {
  NSString* directory = path.stringByDeletingLastPathComponent;
  NSString* tempPath = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@".gitup-tmp-%@", [[NSUUID UUID] UUIDString]]];
  const char* tempFilePath = tempPath.fileSystemRepresentation;
  int fd = open(tempFilePath, O_CREAT | O_EXCL | O_WRONLY, S_IRUSR | S_IWUSR);
  CHECK_POSIX_FUNCTION_CALL(return NO, fd, >= 0);
  BOOL success = YES;
  const uint8_t* ptr = (const uint8_t*)bytes;
  size_t remaining = length;
  while (remaining > 0) {
    ssize_t written = write(fd, ptr, remaining);
    if (written < 0) {
      if (errno == EINTR) {
        continue;
      }
      GC_SET_GENERIC_ERROR(@"%s", strerror(errno));
      XLOG_DEBUG_UNREACHABLE();
      success = NO;
      break;
    }
    ptr += written;
    remaining -= (size_t)written;
  }
  close(fd);
  if (!success) {
    unlink(tempFilePath);
    return NO;
  }
  if (rename(tempFilePath, path.fileSystemRepresentation) != 0) {
    int renameErrno = errno;
    unlink(tempFilePath);
    errno = renameErrno;
    CHECK_POSIX_FUNCTION_CALL(return NO, -1, == 0);
  }
  return YES;
}

static BOOL _CloneOrCopyFileAtPath(NSString* sourcePath, NSString* destinationPath, NSError** error) {
  NSString* directory = destinationPath.stringByDeletingLastPathComponent;
  NSString* tempPath = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@".gitup-tmp-%@", [[NSUUID UUID] UUIDString]]];
  const char* src = sourcePath.fileSystemRepresentation;
  const char* tempDst = tempPath.fileSystemRepresentation;
  const char* dst = destinationPath.fileSystemRepresentation;
  if ((clonefile(src, tempDst, 0) == 0) || (copyfile(src, tempDst, NULL, COPYFILE_DATA) == 0)) {
    chmod(tempDst, S_IRUSR | S_IWUSR);
    if (rename(tempDst, dst) == 0) {
      return YES;
    }
    int renameErrno = errno;
    unlink(tempDst);
    errno = renameErrno;
    CHECK_POSIX_FUNCTION_CALL(return NO, -1, == 0);
  }
  int copyErrno = errno;
  unlink(tempDst);
  errno = copyErrno;
  CHECK_POSIX_FUNCTION_CALL(return NO, -1, == 0);
  return NO;
}

#if !TARGET_OS_IPHONE

static int _GitLFSApply(git_filter* self, void** payload, git_buf* to, const git_buf* from, const git_filter_source* src) {
  if (from->size > 0) {
    @autoreleasepool {
      CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
      NSMutableArray* arguments = [[NSMutableArray alloc] init];
      if (git_filter_source_mode(src) == GIT_FILTER_SMUDGE) {  // ODB -> Worktree
        [arguments addObject:@"smudge"];
      } else if (git_filter_source_mode(src) == GIT_FILTER_CLEAN) {  // Worktree -> ODB
        [arguments addObject:@"clean"];
      } else {
        XLOG_DEBUG_UNREACHABLE();
        return -1;
      }
      [arguments addObject:@"--"];
      [arguments addObject:GCFileSystemPathFromGitPath(git_filter_source_path(src))];
      GCTask* task = [[GCTask alloc] initWithExecutablePath:_gitLFSExecutablePath];
      task.currentDirectoryPath = _MakeDirectoryPath(git_repository_workdir(git_filter_source_repo(src)));
      NSString* lfsDirectory = [_gitLFSExecutablePath stringByDeletingLastPathComponent];
      if (lfsDirectory.length) {
        const char* currentPathEnv = getenv("PATH");
        NSString* currentPath = currentPathEnv ? [NSString stringWithUTF8String:currentPathEnv] : @"/usr/bin:/bin:/usr/sbin:/sbin";
        if (![[currentPath componentsSeparatedByString:@":"] containsObject:lfsDirectory]) {
          task.additionalEnvironment = @{@"PATH" : [NSString stringWithFormat:@"%@:%@", lfsDirectory, currentPath]};
        }
      }
      int status;
      NSData* stdinData = [[NSData alloc] initWithBytesNoCopy:from->ptr length:from->size freeWhenDone:NO];
      NSData* stdoutData;
      if (![task runWithArguments:arguments stdin:stdinData stdout:&stdoutData stderr:NULL exitStatus:&status error:NULL]) {
        XLOG_ERROR(@"git-lfs tool failed executing");
        giterr_set_str(GITERR_FILTER, "git-lfs tool failed executing");
        return -1;
      }
      XLOG_VERBOSE(@"Executed git-lfs tool in %.3f seconds", CFAbsoluteTimeGetCurrent() - time);
      if (status != 0) {
        XLOG_ERROR(@"git-lfs tool exited with non-zero status (%i)", status);
        giterr_set_str(GITERR_FILTER, "git-lfs tool exited with non-zero status");
        return -1;
      }
      if (git_buf_set(to, stdoutData.bytes, stdoutData.length) < 0) {  // TODO: Avoid copying data
        return -1;
      }
    }
  }
  return 0;
}

#endif

@implementation GCRepository {
#if !TARGET_OS_IPHONE
  BOOL _didTrySSHAgent;
  NSMutableArray* _privateKeyList;
  NSUInteger _privateKeyIndex;
#endif

  BOOL _hasFetchProgressDelegate;
  float _lastFetchProgress;
  BOOL _hasPushProgressDelegate;
  float _lastPushProgress;
}

// We can't guarantee XLFacility has been initialized yet as +load method can be called in arbitrary order
+ (void)load {
  assert(pthread_main_np() > 0);

  assert(git_libgit2_features() & GIT_FEATURE_THREADS);
  assert(git_libgit2_features() & GIT_FEATURE_HTTPS);
  assert(git_libgit2_features() & GIT_FEATURE_SSH);
  assert(git_libgit2_init() >= 1);

#if !TARGET_OS_IPHONE
  _gitLFSExecutablePath = _FindGitLFSExecutablePath();
  if (_gitLFSExecutablePath) {
    git_filter* filter = calloc(1, sizeof(git_filter));
    filter->version = GIT_FILTER_VERSION;
    filter->attributes = "filter=lfs";
    filter->apply = _GitLFSApply;
    assert(git_filter_register("lfs", filter, -1) == 0);  // Priority must be lower than CRLF and IDENT built-in filters
  }
#endif
}

+ (NSURL *)repositoryURLContainingURL:(NSURL *)url error:(NSError *__autoreleasing *)error {
  NSParameterAssert(url.isFileURL);

  git_buf repoBuffer = {0};

  int result = git_repository_discover(&repoBuffer, GCGitPathFromFileSystemPath(url.path), false, NULL);
  if (result == GIT_OK) {
    NSString* repoPath = [[NSString alloc] initWithBytes:repoBuffer.ptr length:repoBuffer.size encoding:NSUTF8StringEncoding];
    NSURL* repoURL = [NSURL fileURLWithPath:repoPath];
    git_buf_dispose(&repoBuffer);

    // Need to trim the .git from the path, otherwise it works but the document title is .git.

    if ([repoURL.lastPathComponent isEqualToString:@".git"]) {
      return [repoURL URLByDeletingLastPathComponent];
    } else {
      XLOG_WARNING(@"Discovered repository URL not ending in .git: “%@”", repoURL.path);
      return repoURL;
    }
  }

  if (result == GIT_ENOTFOUND) {
    GC_SET_ERROR(kGCErrorCode_NotFound, @"No repository found");
  } else {
    GC_SET_GENERIC_ERROR(@"Error %d", result);
  }
  return nil;
}

- (instancetype)initWithRepository:(git_repository*)repository error:(NSError**)error {
  if ((self = [super init])) {
    _private = repository;
    _repositoryPath = _MakeDirectoryPath(git_repository_path(_private));
    _workingDirectoryPath = _MakeDirectoryPath(git_repository_workdir(_private));
  }
  return self;
}

- (void)dealloc {
  git_repository_free(_private);
}

- (NSString*)description {
  return [NSString stringWithFormat:@"%@ at path \"%@\"", self.class, _repositoryPath];
}

#pragma mark - Initialization

- (instancetype)initWithExistingLocalRepository:(NSString*)path error:(NSError**)error {
  git_repository* repository;
  CALL_LIBGIT2_FUNCTION_RETURN(nil, git_repository_open, &repository, path.fileSystemRepresentation);
  return [self initWithRepository:repository error:error];
}

- (instancetype)initWithNewLocalRepository:(NSString*)path bare:(BOOL)bare error:(NSError**)error {
  return [self initWithNewLocalRepository:path bare:bare defaultBranchName:nil error:error];
}

- (instancetype)initWithNewLocalRepository:(NSString*)path bare:(BOOL)bare defaultBranchName:(NSString*)defaultBranchName error:(NSError**)error {
  git_repository_init_options options = GIT_REPOSITORY_INIT_OPTIONS_INIT;
  options.flags = GIT_REPOSITORY_INIT_NO_REINIT | GIT_REPOSITORY_INIT_MKPATH;
  if (bare) {
    options.flags |= GIT_REPOSITORY_INIT_BARE;
  }

  if (defaultBranchName) {
    options.initial_head = defaultBranchName.UTF8String;
  }

  git_repository* repository;
  CALL_LIBGIT2_FUNCTION_RETURN(nil, git_repository_init_ext, &repository, path.fileSystemRepresentation, &options);
  return [self initWithRepository:repository error:error];
}

#pragma mark - Accessors

- (BOOL)isReadOnly {
  return !_IsDirectoryWritable(git_repository_path(_private));
}

- (BOOL)isBare {
  return (git_repository_is_bare(_private) > 0 ? YES : NO);
}

- (BOOL)isShallow {
  return (git_repository_is_shallow(_private) > 0 ? YES : NO);  // TODO: This could actually fail
}

static int _ReferenceForEachCallback(const char* refname, void* payload) {
  return GIT_PASSTHROUGH;
}

// Reimplementation of git_repository_is_empty() that accepts the unborn HEAD to point to any branch
- (BOOL)isEmpty {
  BOOL empty = YES;
  int status = git_reference_foreach_name(_private, _ReferenceForEachCallback, NULL);
  if (status == GIT_PASSTHROUGH) {
    empty = NO;
  } else if (status != GIT_OK) {
    XLOG_DEBUG_UNREACHABLE();
    LOG_LIBGIT2_ERROR(status);
    empty = NO;
  } else {
    status = git_repository_head_unborn(_private);
    if (status == 0) {
      empty = NO;
    } else if (status < 0) {
      XLOG_DEBUG_UNREACHABLE();
      LOG_LIBGIT2_ERROR(status);
      empty = NO;
    }
  }
  return empty;
}

- (GCRepositoryState)state {
  switch (git_repository_state(_private)) {
    case GIT_REPOSITORY_STATE_NONE:
      return kGCRepositoryState_None;
    case GIT_REPOSITORY_STATE_MERGE:
      return kGCRepositoryState_Merge;
    case GIT_REPOSITORY_STATE_REVERT:
      return kGCRepositoryState_Revert;
    case GIT_REPOSITORY_STATE_CHERRYPICK:
      return kGCRepositoryState_CherryPick;
    case GIT_REPOSITORY_STATE_BISECT:
      return kGCRepositoryState_Bisect;
    case GIT_REPOSITORY_STATE_REBASE:
      return kGCRepositoryState_Rebase;
    case GIT_REPOSITORY_STATE_REBASE_INTERACTIVE:
      return kGCRepositoryState_RebaseInteractive;
    case GIT_REPOSITORY_STATE_REBASE_MERGE:
      return kGCRepositoryState_RebaseMerge;
    case GIT_REPOSITORY_STATE_APPLY_MAILBOX:
      return kGCRepositoryState_ApplyMailbox;
    case GIT_REPOSITORY_STATE_APPLY_MAILBOX_OR_REBASE:
      return kGCRepositoryState_ApplyMailboxOrRebase;
  }
  XLOG_DEBUG_UNREACHABLE();
  return 0;
}

#pragma mark - Utilities

- (BOOL)cleanupState:(NSError**)error {
  CALL_LIBGIT2_FUNCTION_RETURN(NO, git_repository_state_cleanup, _private);
  return YES;
}

- (BOOL)checkPathNotIgnored:(NSString*)path error:(NSError**)error {
  int ignored;
  CALL_LIBGIT2_FUNCTION_RETURN(NO, git_ignore_path_is_ignored, &ignored, self.private, GCGitPathFromFileSystemPath(path));
  if (ignored) {
    GC_SET_GENERIC_ERROR(@"Path is ignored");
    return NO;
  }
  return YES;
}

- (NSURL*)absoluteURLForFile:(NSString*)path {
  NSString* absolutePath = [self absolutePathForFile:path];
  return [NSURL fileURLWithPath:absolutePath];
}

- (NSString*)absolutePathForFile:(NSString*)path {
  XLOG_CHECK(_workingDirectoryPath && path.length);
  return [_workingDirectoryPath stringByAppendingPathComponent:path];
}

- (BOOL)safeDeleteFile:(NSString*)path error:(NSError**)error {
#if TARGET_OS_IPHONE
  return [[NSFileManager defaultManager] removeItemAtPath:[self absolutePathForFile:path] error:error];
#else
  return [[NSFileManager defaultManager] moveItemAtPathToTrash:[self absolutePathForFile:path] error:error];
#endif
}

- (NSString*)privateAppDirectoryPath {
  NSString* path = [_repositoryPath stringByAppendingPathComponent:[[NSBundle mainBundle] bundleIdentifier]];

  BOOL isDirectory;
  if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory]) {
    if (!isDirectory) {
      XLOG_DEBUG_UNREACHABLE();
      return nil;
    }
  } else {
    NSError* error;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:&error]) {
      XLOG_ERROR(@"Failed creating private app directory at \"%@\"", path);
      return nil;
    }
  }

  if (!_IsDirectoryWritable(path.fileSystemRepresentation)) {
    XLOG_ERROR(@"Private app directory at \"%@\" is not writable", path);
    return nil;
  }
  return path;
}

- (NSString*)privateTemporaryFilePath {
  return [self.privateAppDirectoryPath stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];  // Ignore errors
}

- (BOOL)exportBlobWithSHA1:(NSString*)sha1 toPath:(NSString*)path error:(NSError**)error {
  git_oid oid;
  if (!GCGitOIDFromSHA1(sha1, &oid, error)) {
    return NO;
  }
  return [self exportBlobWithOID:&oid toPath:path error:error];
}

static NSString* _LFSObjectPathInStorageDirectory(NSString* storageDirectory, NSString* lfsOID) {
  if (!storageDirectory.length) {
    return nil;
  }
  NSString* prefix1 = [lfsOID substringWithRange:NSMakeRange(0, 2)];
  NSString* prefix2 = [lfsOID substringWithRange:NSMakeRange(2, 2)];
  NSString* objectPath = [[[[storageDirectory stringByAppendingPathComponent:@"objects"] stringByAppendingPathComponent:prefix1] stringByAppendingPathComponent:prefix2] stringByAppendingPathComponent:lfsOID];
  BOOL isDirectory = NO;
  if ([[NSFileManager defaultManager] fileExistsAtPath:objectPath isDirectory:&isDirectory] && !isDirectory) {
    return objectPath;
  }
  return nil;
}

- (NSString*)_localLFSObjectPathForOID:(NSString*)lfsOID {
  if (lfsOID.length != 64) {
    return nil;
  }
  NSString* commonDirectoryPath = _MakeDirectoryPath(git_repository_commondir(_private));
  NSString* configuredStorage = [[self readConfigOptionForVariable:@"lfs.storage" error:NULL] value];
  if (configuredStorage.length > 0) {
    configuredStorage = configuredStorage.stringByExpandingTildeInPath;
    if (configuredStorage.absolutePath) {
      return _LFSObjectPathInStorageDirectory(configuredStorage, lfsOID);
    }
    // git-lfs resolves relative lfs.storage paths against the repository's common git directory.
    NSString* commonRelativePath = _LFSObjectPathInStorageDirectory([commonDirectoryPath stringByAppendingPathComponent:configuredStorage], lfsOID);
    if (commonRelativePath || !self.workingDirectoryPath) {
      return commonRelativePath;
    }
    return _LFSObjectPathInStorageDirectory([self.workingDirectoryPath stringByAppendingPathComponent:configuredStorage], lfsOID);
  }
  return _LFSObjectPathInStorageDirectory([commonDirectoryPath stringByAppendingPathComponent:@"lfs"], lfsOID);
}

- (GCLFSResolutionStatus)_resolveBlobWithSHA1:(NSString*)sha1
                                   exportPath:(NSString*)exportPath
                                copyLFSObject:(BOOL)copyLFSObject
                         allowPointerFallback:(BOOL)allowPointerFallback
                                 resolvedPath:(NSString**)resolvedPath
                              expectedLFSSize:(uint64_t*)expectedLFSSize
                                        error:(NSError**)error {
  if (resolvedPath) {
    *resolvedPath = nil;
  }
  if (expectedLFSSize) {
    *expectedLFSSize = 0;
  }
  git_oid oid;
  if (!GCGitOIDFromSHA1(sha1, &oid, error)) {
    return kGCLFSResolutionStatus_Failed;
  }
  git_blob* blob = NULL;
  CALL_LIBGIT2_FUNCTION_RETURN(kGCLFSResolutionStatus_Failed, git_blob_lookup, &blob, self.private, &oid);

  GCLFSResolutionStatus status = kGCLFSResolutionStatus_Failed;
  const void* rawBytes = git_blob_rawcontent(blob);
  size_t rawSize = (size_t)git_blob_rawsize(blob);
  NSString* lfsOID = nil;
  uint64_t lfsSize = 0;
  if (_ParseGitLFSPointer(rawBytes, rawSize, &lfsOID, &lfsSize)) {
    if (expectedLFSSize) {
      *expectedLFSSize = lfsSize;
    }
    NSString* localObjectPath = [self _localLFSObjectPathForOID:lfsOID];
    if (localObjectPath) {
      if (!copyLFSObject) {
        if (resolvedPath) {
          *resolvedPath = localObjectPath;
        }
        status = kGCLFSResolutionStatus_Resolved;
      } else if (_CloneOrCopyFileAtPath(localObjectPath, exportPath, error)) {
        if (resolvedPath) {
          *resolvedPath = exportPath;
        }
        status = kGCLFSResolutionStatus_Resolved;
      }
    } else if (allowPointerFallback) {
      if (_WriteBytesToFileAtPath(rawBytes, rawSize, exportPath, error)) {
        if (resolvedPath) {
          *resolvedPath = exportPath;
        }
        status = kGCLFSResolutionStatus_MissingObject;
      }
    } else {
      if (copyLFSObject && (exportPath.length > 0)) {
        unlink(exportPath.fileSystemRepresentation);
      }
      status = kGCLFSResolutionStatus_MissingObject;
    }
  } else if (exportPath.length == 0) {
    GC_SET_GENERIC_ERROR(@"Missing export path for non-LFS blob");
  } else if (_WriteBytesToFileAtPath(rawBytes, rawSize, exportPath, error)) {
    if (resolvedPath) {
      *resolvedPath = exportPath;
    }
    status = kGCLFSResolutionStatus_NotLFS;
  }

  git_blob_free(blob);
  return status;
}

- (GCLFSResolutionStatus)exportBlobWithSHA1:(NSString*)sha1
                                     toPath:(NSString*)path
               resolvingLFSWithExpectedSize:(uint64_t*)expectedLFSSize
                       allowPointerFallback:(BOOL)allowPointerFallback
                                      error:(NSError**)error {
  return [self _resolveBlobWithSHA1:sha1
                         exportPath:path
                      copyLFSObject:YES
               allowPointerFallback:allowPointerFallback
                       resolvedPath:NULL
                    expectedLFSSize:expectedLFSSize
                              error:error];
}

- (GCLFSResolutionStatus)resolveBlobWithSHA1:(NSString*)sha1
                                  exportPath:(NSString*)exportPath
                                resolvedPath:(NSString**)resolvedPath
                             expectedLFSSize:(uint64_t*)expectedLFSSize
                                       error:(NSError**)error {
  return [self _resolveBlobWithSHA1:sha1
                         exportPath:exportPath
                      copyLFSObject:NO
               allowPointerFallback:NO
                       resolvedPath:resolvedPath
                    expectedLFSSize:expectedLFSSize
                              error:error];
}

- (GCLFSResolutionStatus)resolveWorkingDirectoryFile:(NSString*)path
                                     exportDirectory:(NSString*)exportDirectory
                                        resolvedPath:(NSString**)resolvedPath
                                     expectedLFSSize:(uint64_t*)expectedLFSSize
                                               error:(NSError**)error {
  if (resolvedPath) {
    *resolvedPath = nil;
  }
  if (expectedLFSSize) {
    *expectedLFSSize = 0;
  }
  NSString* fullPath = [self absolutePathForFile:path];
  if (!fullPath) {
    GC_SET_GENERIC_ERROR(@"Repository has no working directory");
    return kGCLFSResolutionStatus_Failed;
  }
  struct stat fileInfo;
  CALL_POSIX_FUNCTION_RETURN(kGCLFSResolutionStatus_Failed, stat, fullPath.fileSystemRepresentation, &fileInfo);
  if ((fileInfo.st_size == 0) || (fileInfo.st_size >= kMaxGitLFSPointerSize)) {
    if (resolvedPath) {
      *resolvedPath = fullPath;
    }
    return kGCLFSResolutionStatus_NotLFS;
  }

  int fd = open(fullPath.fileSystemRepresentation, O_RDONLY);
  CHECK_POSIX_FUNCTION_CALL(return kGCLFSResolutionStatus_Failed, fd, >= 0);
  char buffer[kMaxGitLFSPointerSize];
  ssize_t bytesRead = read(fd, buffer, (size_t)fileInfo.st_size);
  close(fd);
  if (bytesRead < 0) {
    CHECK_POSIX_FUNCTION_CALL(return kGCLFSResolutionStatus_Failed, -1, == 0);
  }

  NSString* lfsOID = nil;
  uint64_t lfsSize = 0;
  if (!_ParseGitLFSPointer(buffer, (size_t)bytesRead, &lfsOID, &lfsSize)) {
    if (resolvedPath) {
      *resolvedPath = fullPath;
    }
    return kGCLFSResolutionStatus_NotLFS;
  }

  if (expectedLFSSize) {
    *expectedLFSSize = lfsSize;
  }
  NSString* localObjectPath = [self _localLFSObjectPathForOID:lfsOID];
  if (!localObjectPath) {
    return kGCLFSResolutionStatus_MissingObject;
  }
  if (exportDirectory.length > 0) {
    NSString* exportedPath = [exportDirectory stringByAppendingPathComponent:lfsOID];
    NSString* extension = path.pathExtension;
    if (extension.length > 0) {
      exportedPath = [exportedPath stringByAppendingPathExtension:extension];
    }
    if (!_CloneOrCopyFileAtPath(localObjectPath, exportedPath, error)) {
      return kGCLFSResolutionStatus_Failed;
    }
    if (resolvedPath) {
      *resolvedPath = exportedPath;
    }
  } else if (resolvedPath) {
    *resolvedPath = localObjectPath;
  }
  return kGCLFSResolutionStatus_Resolved;
}

#if !TARGET_OS_IPHONE

- (NSString*)pathForHookWithName:(NSString*)name {
  NSString* hooksPath = [[self readConfigOptionForVariable:@"core.hooksPath" error:NULL] value];
  if (hooksPath.length > 0) {
    hooksPath = hooksPath.stringByExpandingTildeInPath;
    if (!hooksPath.absolutePath) {
      hooksPath = [self.workingDirectoryPath stringByAppendingPathComponent:hooksPath];
    }
  } else {
    // Hooks live in the repository's common directory, which is shared by all
    // linked worktrees. self.repositoryPath is the per-worktree git directory,
    // which for a linked worktree never contains a hooks directory, so looking
    // it up there made hooks silently unavailable in worktrees (issue #1053).
    hooksPath = [_MakeDirectoryPath(git_repository_commondir(_private)) stringByAppendingPathComponent:@"hooks"];
  }
  NSString* path = [hooksPath stringByAppendingPathComponent:name];
  return [[NSFileManager defaultManager] isExecutableFileAtPath:path] ? path : nil;
}

- (NSString*)getPATHUsingShell:(NSString*)shell error:(NSError**)error {
  GCTask* task = [[GCTask alloc] initWithExecutablePath:shell];
  NSData* data;
  // `-l` is not supported with `-c` in all shells (tcsh), so try without.
  // Some shells use quoting of $PATH to trigger POSIX compatibility behavior (fish).
  // Not all shells support `-n` on `echo`.
  if (![task runWithArguments:@[ @"-l", @"-c", @"echo \"$PATH\"" ] stdin:NULL stdout:&data stderr:NULL exitStatus:NULL error:error] && ![task runWithArguments:@[ @"-c", @"echo \"$PATH\"" ] stdin:NULL stdout:&data stderr:NULL exitStatus:NULL error:error]) {
    return nil;
  }
  return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
}

- (BOOL)runHookWithName:(NSString*)name arguments:(NSArray*)arguments standardInput:(NSString*)standardInput error:(NSError**)error {
  NSString* path = [self pathForHookWithName:name];
  if (path) {
    static NSString* cachedPATH = nil;
    if (cachedPATH == nil) {
      cachedPATH = [self getPATHUsingShell:NSProcessInfo.processInfo.environment[@"SHELL"] error:error] ?: [self getPATHUsingShell:@"/bin/sh" error:error];
      XLOG_DEBUG_CHECK(cachedPATH);
    }

    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    GCTask* task = [[GCTask alloc] initWithExecutablePath:path];
    task.currentDirectoryPath = self.workingDirectoryPath;  // TODO: Is this the right working directory?
    task.additionalEnvironment = @{@"PATH" : cachedPATH};
    task.fallBackToDefaultInterpreter = YES;
    int status;
    NSData* stdoutData;
    NSData* stderrData;
    if (![task runWithArguments:arguments stdin:[standardInput dataUsingEncoding:NSUTF8StringEncoding] stdout:&stdoutData stderr:&stderrData exitStatus:&status error:error]) {
      XLOG_ERROR(@"Failed executing '%@' hook", name);
      return NO;
    }
    XLOG_VERBOSE(@"Executed '%@' hook in %.3f seconds", name, CFAbsoluteTimeGetCurrent() - time);
    if (status != 0) {
      if (error) {
        NSString* string = [[[NSString alloc] initWithData:(stderrData.length ? stderrData : stdoutData) encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        XLOG_DEBUG_CHECK(string);
        NSDictionary* info = @{
          NSLocalizedDescriptionKey : [NSString stringWithFormat:@"Hook '%@' exited with non-zero status (%i)", name, status],
          NSLocalizedRecoverySuggestionErrorKey : (string ? string : @"")
        };
        *error = [NSError errorWithDomain:GCErrorDomain code:status userInfo:info];
      }
      return NO;
    }
  }
  return YES;
}

#endif

#if DEBUG

- (GCDiff*)checkUnifiedStatus:(NSError**)error {
  return [self diffWorkingDirectoryWithHEAD:nil options:(kGCDiffOption_IncludeUntracked | kGCDiffOption_FindRenames) maxInterHunkLines:0 maxContextLines:0 error:error];
}

- (GCDiff*)checkIndexStatus:(NSError**)error {
  return [self diffRepositoryIndexWithHEAD:nil options:kGCDiffOption_FindRenames maxInterHunkLines:0 maxContextLines:0 error:error];
}

- (GCDiff*)checkWorkingDirectoryStatus:(NSError**)error {
  return [self diffWorkingDirectoryWithRepositoryIndex:nil options:kGCDiffOption_IncludeUntracked maxInterHunkLines:0 maxContextLines:0 error:error];
}

- (BOOL)checkRepositoryDirty:(BOOL)includeUntracked {
  git_status_options options = GIT_STATUS_OPTIONS_INIT;
  options.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR;
  options.flags = includeUntracked ? GIT_STATUS_OPT_INCLUDE_UNTRACKED : 0;
  git_status_list* list;
  int status = git_status_list_new(&list, self.private, &options);
  if (status != GIT_OK) {
    LOG_LIBGIT2_ERROR(status);
    XLOG_DEBUG_UNREACHABLE();
    return NO;
  }
  BOOL dirty = git_status_list_entrycount(list) > 0;
  git_status_list_free(list);
  return dirty;
}

- (instancetype)initWithClonedRepositoryFromURL:(NSURL*)url toPath:(NSString*)path usingDelegate:(id<GCRepositoryDelegate>)delegate recursive:(BOOL)recursive error:(NSError**)error {
  if ((self = [self initWithNewLocalRepository:path bare:NO error:error])) {
    _delegate = delegate;
    GCRemote* remote = [self addRemoteWithName:@"origin" url:url error:error];
    if (!remote || ![self cloneUsingRemote:remote recursive:recursive error:error]) {
      return nil;
    }
  }
  return self;
}

#endif

#pragma mark Remote Callbacks

- (void)willStartRemoteTransferWithURL:(NSURL*)url {
  if ([_delegate respondsToSelector:@selector(repository:willStartTransferWithURL:)]) {
    if ([NSThread isMainThread]) {
      [_delegate repository:self willStartTransferWithURL:url];
    } else {
      dispatch_async(dispatch_get_main_queue(), ^{
        [_delegate repository:self willStartTransferWithURL:url];
      });
    }
  }
}

- (void)didFinishRemoteTransferWithURL:(NSURL*)url success:(BOOL)success {
  if ([_delegate respondsToSelector:@selector(repository:didFinishTransferWithURL:success:)]) {
    if ([NSThread isMainThread]) {
      [_delegate repository:self didFinishTransferWithURL:url success:success];
    } else {
      dispatch_async(dispatch_get_main_queue(), ^{
        [_delegate repository:self didFinishTransferWithURL:url success:success];
      });
    }
  }
}

static int _CredentialsCallback(git_cred** cred, const char* url, const char* user, unsigned int allowed_types, void* payload) {
  GCRepository* repository = (__bridge GCRepository*)payload;
  if (allowed_types & GIT_CREDTYPE_SSH_KEY) {
#if !TARGET_OS_IPHONE
    if (!repository->_didTrySSHAgent) {
      repository->_didTrySSHAgent = YES;
      return git_cred_ssh_key_from_agent(cred, user);
    }
#endif

#if !TARGET_OS_IPHONE
    if (repository->_privateKeyList == nil) {
      XLOG_WARNING(@"SSH Agent did not find any key for \"%s\"", url);
      NSMutableArray* array = [[NSMutableArray alloc] init];
      NSString* basePath = [NSHomeDirectory() stringByAppendingPathComponent:@".ssh"];
      for (NSString* file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:basePath error:NULL]) {
        if ([file hasPrefix:@"."]) {
          continue;
        }
        if ([file hasSuffix:@".pub"]) {
          continue;
        }
        if ([file isEqualToString:@"authorized_keys"] || [file isEqualToString:@"config"] || [file isEqualToString:@"known_hosts"]) {
          continue;
        }
        NSString* path = [basePath stringByAppendingPathComponent:file];
        if ([[[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileType] isEqualToString:NSFileTypeRegular]) {
          [array addObject:path];
        }
      }
      repository->_privateKeyList = array;
    }
    if (repository->_privateKeyIndex < [repository->_privateKeyList count]) {
      const char* path = [[repository->_privateKeyList objectAtIndex:repository->_privateKeyIndex++] fileSystemRepresentation];
      XLOG_VERBOSE(@"Trying SSH key \"%s\" for \"%s\"", path, url);
      return git_cred_ssh_key_new(cred, user, NULL, path, NULL);  // TODO: Handle passphrases
    }
#endif

    __block NSString* username = nil;
    __block NSString* publicPath = nil;
    __block NSString* privatePath = nil;
    __block NSString* passphrase = nil;
    __block BOOL success;
    if ([repository.delegate respondsToSelector:@selector(repository:requiresSSHAuthenticationForURL:user:username:publicKeyPath:privateKeyPath:passphrase:)]) {  // Must use sync dispatch
      if ([NSThread isMainThread]) {
        success = [repository.delegate repository:repository
                  requiresSSHAuthenticationForURL:GCURLFromGitURL([NSString stringWithUTF8String:url])
                                             user:[NSString stringWithUTF8String:user]
                                         username:&username
                                    publicKeyPath:&publicPath
                                   privateKeyPath:&privatePath
                                       passphrase:&passphrase];
      } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
          success = [repository.delegate repository:repository
                    requiresSSHAuthenticationForURL:GCURLFromGitURL([NSString stringWithUTF8String:url])
                                               user:[NSString stringWithUTF8String:user]
                                           username:&username
                                      publicKeyPath:&publicPath
                                     privateKeyPath:&privatePath
                                         passphrase:&passphrase];
        });
      }
      if (success) {
        return git_cred_ssh_key_new(cred, username.UTF8String, publicPath.fileSystemRepresentation, privatePath.fileSystemRepresentation, passphrase.UTF8String);
      }
      return GIT_EUSER;
    }
  }
  if (allowed_types & GIT_CREDTYPE_USERPASS_PLAINTEXT) {
    if ([repository.delegate respondsToSelector:@selector(repository:requiresPlainTextAuthenticationForURL:user:username:password:)]) {  // Must use sync dispatch
      __block NSString* username = nil;
      __block NSString* password = nil;
      __block BOOL success;
      if ([NSThread isMainThread]) {
        success = [repository.delegate repository:repository
            requiresPlainTextAuthenticationForURL:GCURLFromGitURL([NSString stringWithUTF8String:url])
                                             user:(user ? [NSString stringWithUTF8String:user] : nil)
                                             username:&username
                                         password:&password];
      } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
          success = [repository.delegate repository:repository
              requiresPlainTextAuthenticationForURL:GCURLFromGitURL([NSString stringWithUTF8String:url])
                                               user:(user ? [NSString stringWithUTF8String:user] : nil)
                                               username:&username
                                           password:&password];
        });
      }
      if (success) {
        return git_cred_userpass_plaintext_new(cred, username.UTF8String, password.UTF8String);
      }
      return GIT_EUSER;
    }
  }
  return GIT_PASSTHROUGH;
}

// Called when fetching only
static int _TransportMessageCallback(const char* str, int len, void* payload) {
  XLOG_VERBOSE(@"Remote transport message: %@", [[[NSString alloc] initWithBytes:str length:len encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]]);
  return GIT_OK;
}

// Called when fetching only
static int _FetchTransferProgressCallback(const git_transfer_progress* stats, void* payload) {
  XLOG_DEBUG(@"Remote fetched %u / %u objects (%zu bytes)", stats->received_objects, stats->total_objects, stats->received_bytes);
  GCRepository* repository = (__bridge GCRepository*)payload;
  if (repository->_hasFetchProgressDelegate) {
    float progress = roundf(100.0 * (float)(stats->received_objects + stats->indexed_objects) / (float)(2 * stats->total_objects));
    if (progress > repository->_lastFetchProgress) {
      if ([NSThread isMainThread]) {
        [repository.delegate repository:repository updateTransferProgress:(progress / 100.0) transferredBytes:stats->received_bytes];
      } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          [repository.delegate repository:repository updateTransferProgress:(progress / 100.0) transferredBytes:stats->received_bytes];
        });
      }
      repository->_lastFetchProgress = progress;
    }
  }
  return GIT_OK;
}

// Called when fetching or pushing
static int _UpdateTipsCallback(const char* refname, const git_oid* a, const git_oid* b, void* data) {
  char bufferA[8];
  char bufferB[8];
  XLOG_VERBOSE(@"Remote updated \"%s\" from %s to %s", refname, git_oid_tostr(bufferA, sizeof(bufferA), a), git_oid_tostr(bufferB, sizeof(bufferB), b));
  GCRepository* repository = (__bridge GCRepository*)data;
  repository->_lastUpdatedTips += 1;
  return GIT_OK;
}

// Called when pushing only
static int _PackbuilderProgressCallback(int stage, unsigned int current, unsigned int total, void* payload) {
  XLOG_DEBUG(@"Remote packed %u / %u objects", current, total);
  return GIT_OK;
}

// Called when pushing only
static int _PushTransferProgressCallback(unsigned int current, unsigned int total, size_t bytes, void* payload) {
  XLOG_DEBUG(@"Pushed %u / %u objects (%zu bytes)", current, total, bytes);
  GCRepository* repository = (__bridge GCRepository*)payload;
  if (repository->_hasPushProgressDelegate) {
    float progress = roundf(100.0 * (float)current / (float)total);
    if (progress > repository->_lastPushProgress) {
      if ([NSThread isMainThread]) {
        [repository.delegate repository:repository updateTransferProgress:(progress / 100.0) transferredBytes:bytes];
      } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          [repository.delegate repository:repository updateTransferProgress:(progress / 100.0) transferredBytes:bytes];
        });
      }
      repository->_lastPushProgress = progress;
    }
  }
  return GIT_OK;
}

// Called when pushing only
static int _PushUpdateReferenceCallback(const char* refspec, const char* message, void* data) {
  if (message) {
    XLOG_ERROR(@"Failed updating remote reference '%s': %s", refspec, message);
    giterr_set_str(GITERR_NET, [[NSString stringWithFormat:@"remote reference '%s' failed to update: %s", refspec, message] UTF8String]);
    return GIT_ERROR;
  }
  return GIT_OK;
}

// Called when pushing only
static int _PushNegotiationCallback(git_remote* remote, const git_push_update** updates, size_t len, void* payload) {
#if !TARGET_OS_IPHONE
  GCRepository* repository = (__bridge GCRepository*)payload;
  if ([repository pathForHookWithName:@"pre-push"]) {
    NSMutableString* string = [[NSMutableString alloc] init];  // Format is "<local ref> SP <local sha1> SP <remote ref> SP <remote sha1> LF"
    for (size_t i = 0; i < len; ++i) {
      const git_push_update* update = updates[i];
      if (update->src_refname[0]) {
        XLOG_DEBUG_CHECK(update->dst_refname[0] && !git_oid_iszero(&update->dst));
        if (git_oid_iszero(&update->src)) {  // Adding ref: "'src_refname' 0 'dst_refname' OID" -> "refs/heads/master 67890 refs/heads/foreign 0"
          [string appendFormat:@"%s %s ", update->src_refname, git_oid_tostr_s(&update->dst)];
          [string appendFormat:@"%s %s\n", update->dst_refname, git_oid_tostr_s(&update->src)];
        } else {  // Updating ref: "'src_refname' OID 'dst_refname' OID" -> "refs/heads/master 67890 refs/heads/foreign 12345"
          [string appendFormat:@"%s %s ", update->src_refname, git_oid_tostr_s(&update->dst)];
          [string appendFormat:@"%s %s\n", update->dst_refname, git_oid_tostr_s(&update->src)];
        }
      } else {  // Deleting ref: "'' OID 'dst_refname' 0" -> "(delete) 0 refs/heads/foreign 12345"
        XLOG_DEBUG_CHECK(!git_oid_iszero(&update->src) && update->dst_refname[0] && git_oid_iszero(&update->dst));
        [string appendFormat:@"(delete) %s ", git_oid_tostr_s(&update->dst)];
        [string appendFormat:@"%s %s\n", update->dst_refname, git_oid_tostr_s(&update->src)];
      }
    }

    NSError* error;
    const char* remoteURL = git_remote_url(remote);
    if (![repository runHookWithName:@"pre-push"
                           arguments:@[ [NSString stringWithUTF8String:git_remote_name(remote)], remoteURL ? [NSString stringWithUTF8String:remoteURL] : @"" ]
                       standardInput:string
                               error:&error]) {
      const char* message = error.localizedRecoverySuggestion.UTF8String;
      if (message == NULL) {
        message = "pre-push hook exited with non-zero status";
      }
      giterr_set_str(GITERR_NET, message);
      return GIT_ERROR;
    }
  }
#endif
  return GIT_OK;
}

- (void)setRemoteCallbacks:(git_remote_callbacks*)callbacks {
  callbacks->sideband_progress = _TransportMessageCallback;
  // callbacks->completion =
  callbacks->credentials = _CredentialsCallback;
  // callbacks->certificate_check =
  callbacks->transfer_progress = _FetchTransferProgressCallback;
  callbacks->update_tips = _UpdateTipsCallback;
  callbacks->pack_progress = _PackbuilderProgressCallback;
  callbacks->push_transfer_progress = _PushTransferProgressCallback;
  callbacks->push_update_reference = _PushUpdateReferenceCallback;
  callbacks->push_negotiation = _PushNegotiationCallback;
  callbacks->payload = (__bridge void*)self;

#if !TARGET_OS_IPHONE
  _didTrySSHAgent = NO;
  _privateKeyList = nil;
  _privateKeyIndex = 0;
#endif

  _hasFetchProgressDelegate = [_delegate respondsToSelector:@selector(repository:updateTransferProgress:transferredBytes:)];
  _lastFetchProgress = -1.0;
  _hasPushProgressDelegate = [_delegate respondsToSelector:@selector(repository:updateTransferProgress:transferredBytes:)];
  _lastPushProgress = -1.0;

  _lastUpdatedTips = 0;
}

- (NSData*)exportBlobWithOID:(const git_oid*)oid error:(NSError**)error {
  git_blob* blob;
  CALL_LIBGIT2_FUNCTION_RETURN(nil, git_blob_lookup, &blob, self.private, oid);
  NSData* data = [[NSData alloc] initWithBytes:git_blob_rawcontent(blob) length:(NSUInteger)git_blob_rawsize(blob)];
  git_blob_free(blob);
  return data;
}

- (BOOL)exportBlobWithOID:(const git_oid*)oid toPath:(NSString*)path error:(NSError**)error {
  BOOL success = NO;
  git_blob* blob = NULL;
  int fd = -1;

  CALL_LIBGIT2_FUNCTION_GOTO(cleanup, git_blob_lookup, &blob, self.private, oid);
  fd = open(path.fileSystemRepresentation, O_CREAT | O_WRONLY | O_TRUNC, S_IRUSR | S_IWUSR);
  CHECK_POSIX_FUNCTION_CALL(goto cleanup, fd, >= 0);
  if (write(fd, git_blob_rawcontent(blob), (size_t)git_blob_rawsize(blob)) == git_blob_rawsize(blob)) {
    success = YES;
  } else {
    GC_SET_GENERIC_ERROR(@"%s", strerror(errno));
    XLOG_DEBUG_UNREACHABLE();
  }

cleanup:
  if (fd >= 0) {
    close(fd);
  }
  git_blob_free(blob);
  return success;
}

@end
