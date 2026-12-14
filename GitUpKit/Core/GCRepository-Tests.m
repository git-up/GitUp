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

#import <sys/stat.h>

#import "GCTestCase.h"

@implementation GCTests (GCRepository)

- (void)testPrecompose {
  NSString* string = @"héllo Wôrld";
  const char* composed = "héllo Wôrld";
  const char* decomposed = "héllo Wôrld";
  XCTAssertNotEqual(strcmp(composed, decomposed), 0);
  XCTAssertEqual(strcmp(string.UTF8String, composed), 0);
  XCTAssertEqual(strcmp(string.fileSystemRepresentation, decomposed), 0);
}

- (void)testOpen {
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];

  // Create repository
  NSString* output = [self runGitCLTWithRepository:nil command:@"init", path, nil];
  XCTAssertNotNil(output);

  // Open repository
  GCRepository* repo1 = [[GCRepository alloc] initWithExistingLocalRepository:path error:NULL];
  XCTAssertNotNil(repo1);
  XCTAssertFalse(repo1.readOnly);
  repo1 = nil;

  // Test read-only
  XCTAssertTrue([[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions : @(0500)} ofItemAtPath:[path stringByAppendingPathComponent:@".git"] error:NULL]);
  GCRepository* repo2 = [[GCRepository alloc] initWithExistingLocalRepository:path error:NULL];
  XCTAssertNotNil(repo2);
  XCTAssertTrue(repo2.readOnly);
  repo2 = nil;
  XCTAssertTrue([[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions : @(0700)} ofItemAtPath:[path stringByAppendingPathComponent:@".git"] error:NULL]);

  // Destroy repository
  XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);
}

- (void)testRepositoryURLContainingURL {
  NSString* parentPath = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:parentPath withIntermediateDirectories:NO attributes:nil error:NULL]);

  NSString* repositoryPath = [parentPath stringByAppendingPathComponent:@"repository"];
  GCRepository* repository = [self createLocalRepositoryAtPath:repositoryPath bare:NO];
  NSURL* expectedURL = [NSURL fileURLWithPath:repository.workingDirectoryPath];

  NSError* error = nil;
  NSURL* sameDirectoryURL = [GCRepository repositoryURLContainingURL:expectedURL error:&error];
  XCTAssertEqualObjects(sameDirectoryURL.path.stringByStandardizingPath, expectedURL.path.stringByStandardizingPath);
  XCTAssertNil(error);

  NSString* subdirectoryPath = [repository.workingDirectoryPath stringByAppendingPathComponent:@"subdirectory"];
  XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:subdirectoryPath withIntermediateDirectories:NO attributes:nil error:NULL]);
  error = nil;
  NSURL* subdirectoryURL = [GCRepository repositoryURLContainingURL:[NSURL fileURLWithPath:subdirectoryPath] error:&error];
  XCTAssertEqualObjects(subdirectoryURL.path.stringByStandardizingPath, expectedURL.path.stringByStandardizingPath);
  XCTAssertNil(error);

  error = nil;
  XCTAssertNil([GCRepository repositoryURLContainingURL:[NSURL fileURLWithPath:parentPath] error:&error]);
  XCTAssertEqual(error.code, kGCErrorCode_NotFound);

  [self destroyLocalRepository:repository];
  XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:parentPath error:NULL]);
}

@end

@implementation GCEmptyRepositoryTests (GCRepository)

// -initWithNewLocalRepository:bare:error: is called in -setUp
- (void)testInitialization {
  // Check initialization result
  NSString* result = [self runGitCLTWithRepository:self.repository command:@"status", nil];
  XCTAssertTrue([result hasPrefix:@"On branch master"]);
  XCTAssertTrue([result containsString:@"Initial commit"] || [result containsString:@"No commits yet"]);

  // Check properties
  XCTAssertEqualObjects([self.repository.repositoryPath stringByStandardizingPath], [self.temporaryPath stringByAppendingPathComponent:@".git"]);
  XCTAssertEqualObjects([self.repository.workingDirectoryPath stringByStandardizingPath], self.temporaryPath);
  XCTAssertFalse(self.repository.bare);
  XCTAssertTrue(self.repository.empty);
  XCTAssertEqual(self.repository.state, kGCRepositoryState_None);

  // Test re-initializing
  XCTAssertFalse([[GCRepository alloc] initWithNewLocalRepository:self.repository.workingDirectoryPath bare:NO error:NULL]);
}

- (void)testPathForHookWithName {
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];

  // Create dummy local repo
  GCRepository* repository = [self createLocalRepositoryAtPath:path bare:NO];

  NSString* hookName = @"pre-commit";
  XCTAssertEqualObjects([repository pathForHookWithName:hookName], NULL);

  // Create dummy hook file
  NSString* hookFilePath = [[repository.repositoryPath stringByAppendingPathComponent:@"hooks"] stringByAppendingPathComponent:hookName];
  [self _createDummyHookFile:hookFilePath];

  XCTAssertEqualObjects([repository pathForHookWithName:hookName], hookFilePath);

  // Destroy dummy local repository
  [self destroyLocalRepository:repository];
}

- (void)testPathForHookWithName_AbsoluteCustomHooksPath {
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];

  // Create dummy local repo
  GCRepository* repository = [self createLocalRepositoryAtPath:path bare:NO];

  // Set absolute path to core.hooksPath
  NSString* hooksPath = [path stringByAppendingPathComponent:@"custom-hooks-path"];
  XCTAssertTrue([repository writeConfigOptionForLevel:kGCConfigLevel_Local variable:@"core.hooksPath" withValue:hooksPath error:NULL]);

  NSString* hookName = @"pre-commit";
  XCTAssertEqualObjects([repository pathForHookWithName:hookName], NULL);

  // Create dummy hook file
  NSString* hookFilePath = [hooksPath stringByAppendingPathComponent:hookName];
  [self _createDummyHookFile:hookFilePath];

  XCTAssertEqualObjects([repository pathForHookWithName:hookName], hookFilePath);

  // Destroy dummy local repository
  [self destroyLocalRepository:repository];
}

- (void)testPathForHookWithName_RelativeCustomHooksPath {
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];

  // Create dummy local repo
  GCRepository* repository = [self createLocalRepositoryAtPath:path bare:NO];

  // Set relative path to core.hooksPath
  NSString* hooksPath = @"./custom-hooks-path";
  XCTAssertTrue([repository writeConfigOptionForLevel:kGCConfigLevel_Local variable:@"core.hooksPath" withValue:hooksPath error:NULL]);

  NSString* hookName = @"pre-commit";
  XCTAssertEqualObjects([repository pathForHookWithName:hookName], NULL);

  // Create dummy hook file
  NSString* hookFilePath = [[repository.workingDirectoryPath stringByAppendingPathComponent:hooksPath] stringByAppendingPathComponent:hookName];
  [self _createDummyHookFile:hookFilePath];

  XCTAssertEqualObjects([repository pathForHookWithName:hookName], hookFilePath);

  // Destroy dummy local repository
  [self destroyLocalRepository:repository];
}

- (void)_createDummyHookFile:(NSString*)path {
  [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                            withIntermediateDirectories:NO
                                             attributes:NULL
                                                  error:NULL];
  [[NSFileManager defaultManager] createFileAtPath:path
                                          contents:[@"echo 'Hello world'\n" dataUsingEncoding:NSUTF8StringEncoding]
                                        attributes:@{NSFilePosixPermissions : @0x755}];
  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:path]);
}

@end

@implementation GCSingleCommitRepositoryTests (GCRepository)

- (void)testClone {
  NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];

  // Clone repo using HTTPS
  GCRepository* repo1 = [[GCRepository alloc] initWithClonedRepositoryFromURL:GCURLFromGitURL(@"https://github.com/git-up/test-repo-base.git") toPath:path usingDelegate:nil recursive:NO error:NULL];
  XCTAssertNotNil(repo1);
  XCTAssertFalse(repo1.empty);
  repo1 = nil;
  XCTAssert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);

  // Clone repo using SSH (scp-like syntax)
  if (!self.botMode) {
    GCRepository* repo2 = [[GCRepository alloc] initWithClonedRepositoryFromURL:GCURLFromGitURL(@"git@github.com:git-up/test-repo-base.git") toPath:path usingDelegate:nil recursive:NO error:NULL];
    XCTAssertNotNil(repo2);
    XCTAssertFalse(repo2.empty);
    repo2 = nil;
    XCTAssert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);
  }

  // Clone repo using local path
  GCRepository* repo3 = [[GCRepository alloc] initWithClonedRepositoryFromURL:[NSURL fileURLWithPath:self.repository.workingDirectoryPath] toPath:path usingDelegate:nil recursive:NO error:NULL];
  XCTAssertNotNil(repo3);
  XCTAssertFalse(repo3.empty);
  repo3 = nil;
  XCTAssert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);

  // Clone repo with submodules not recursively
  GCRepository* repo4 = [[GCRepository alloc] initWithClonedRepositoryFromURL:GCURLFromGitURL(@"https://github.com/git-up/test-repo-submodules.git") toPath:path usingDelegate:nil recursive:NO error:NULL];
  XCTAssertNotNil(repo4);
  XCTAssertFalse(repo4.empty);
  NSArray* contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[path stringByAppendingPathComponent:@"base"] error:NULL];
  XCTAssertEqualObjects(contents, @[]);  // Submodule directory should be empty
  repo4 = nil;
  XCTAssert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);

  // Clone repo with recursive submodules recursively
  GCRepository* repo5 = [[GCRepository alloc] initWithClonedRepositoryFromURL:GCURLFromGitURL(@"https://github.com/git-up/test-repo-recursive-submodules.git") toPath:path usingDelegate:nil recursive:YES error:NULL];
  XCTAssertNotNil(repo5);
  XCTAssertFalse(repo5.empty);
  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"rebase/.git"] isDirectory:NULL]);
  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"rebase/base/.git"] isDirectory:NULL]);
  repo5 = nil;
  XCTAssert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);
}

@end

@implementation GCMultipleCommitsRepositoryTests (GCRepository)

- (void)testState {
  // Check initial state
  XCTAssertEqual(self.repository.state, kGCRepositoryState_None);

  // Merge topic branch and check state
  XCTAssertTrue([self.repository mergeCommitToHEAD:self.commitA error:NULL]);
  XCTAssertEqual(self.repository.state, kGCRepositoryState_Merge);

  // Reset state
  XCTAssertTrue([self.repository cleanupState:NULL]);
  XCTAssertEqual(self.repository.state, kGCRepositoryState_None);
}

// Regression test for issue #1053: hooks are shared from the repository's common
// directory, so they must be discoverable from a linked worktree. Previously
// -pathForHookWithName: looked up the default hooks directory in the per-worktree
// git directory, which never contains a hooks directory, so hooks were silently
// unavailable in worktrees.
- (void)testPathForHookWithName_FoundFromLinkedWorktree {
  // Create a linked worktree checked out on the topic branch.
  NSString* worktreePath = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString* output = [self runGitCLTWithRepository:self.repository command:@"worktree", @"add", worktreePath, @"topic", nil];
  XCTAssertNotNil(output);  // nil means git exited non-zero, i.e. the worktree wasn't created

  // Open the linked worktree as its own repository.
  GCRepository* worktreeRepository = [[GCRepository alloc] initWithExistingLocalRepository:worktreePath error:NULL];
  XCTAssertNotNil(worktreeRepository);

  NSString* hookName = @"pre-commit";

  // A linked worktree's git directory is separate from the common directory and
  // must not contain the hook.
  NSString* worktreeHookPath = [[worktreeRepository.repositoryPath stringByAppendingPathComponent:@"hooks"] stringByAppendingPathComponent:hookName];
  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:worktreeHookPath]);

  // Install the hook in the main repository's common hooks directory, which is
  // shared with all linked worktrees.
  NSString* commonHookPath = [[self.repository.repositoryPath stringByAppendingPathComponent:@"hooks"] stringByAppendingPathComponent:hookName];
  [[NSFileManager defaultManager] createDirectoryAtPath:[commonHookPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:NULL error:NULL];
  XCTAssertTrue([[NSFileManager defaultManager] createFileAtPath:commonHookPath
                                                        contents:[@"#!/bin/sh\nexit 0\n" dataUsingEncoding:NSUTF8StringEncoding]
                                                      attributes:@{NSFilePosixPermissions : @0o755}]);

  // The worktree must resolve the hook from the shared common directory.
  XCTAssertEqualObjects([worktreeRepository pathForHookWithName:hookName], commonHookPath);

  worktreeRepository = nil;
  [[NSFileManager defaultManager] removeItemAtPath:worktreePath error:NULL];
}

- (void)testExportBlobResolvingLFS_AndWorkingDirectoryResolution {
  NSString* lfsOID = @"4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393";
  NSMutableData* actualImageBytes = [NSMutableData dataWithLength:2048];
  static const uint8_t kPNGHeader[] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'};
  [actualImageBytes replaceBytesInRange:NSMakeRange(0, sizeof(kPNGHeader)) withBytes:kPNGHeader];
  NSString* pointerText = [NSString stringWithFormat:@"version https://git-lfs.github.com/spec/v1\noid sha256:%@\nsize %lu\n",
                                                     lfsOID,
                                                     (unsigned long)actualImageBytes.length];

  // Commit an LFS pointer file directly (without requiring git-lfs filter hook)
  GCCommit* pointerCommit = [self makeCommitWithUpdatedFileAtPath:@"image.png" string:pointerText message:@"Add LFS pointer"];
  XCTAssertNotNil(pointerCommit);
  GCDiff* diff = [self.repository diffCommit:pointerCommit withCommit:self.commit3 filePattern:nil options:0 maxInterHunkLines:0 maxContextLines:0 error:NULL];
  XCTAssertEqual(diff.deltas.count, 1U);
  GCDiffDelta* delta = diff.deltas.firstObject;
  NSString* pointerBlobSHA1 = delta.newFile.SHA1;
  XCTAssertNotNil(pointerBlobSHA1);

  NSString* tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:nil error:NULL]);

  // 1. Missing local LFS object: raw pointer fallback vs no fallback (must also clean up stale file)
  NSString* missingPath = [tempDir stringByAppendingPathComponent:@"missing.png"];
  uint64_t expectedSize = 0;
  NSError* error = nil;
  GCLFSResolutionStatus status = [self.repository exportBlobWithSHA1:pointerBlobSHA1
                                                              toPath:missingPath
                                        resolvingLFSWithExpectedSize:&expectedSize
                                                allowPointerFallback:YES
                                                               error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_MissingObject);
  XCTAssertEqual(expectedSize, (uint64_t)actualImageBytes.length);
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:missingPath], [pointerText dataUsingEncoding:NSUTF8StringEncoding]);

  status = [self.repository exportBlobWithSHA1:pointerBlobSHA1
                                        toPath:missingPath
                  resolvingLFSWithExpectedSize:&expectedSize
                          allowPointerFallback:NO
                                         error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_MissingObject);
  XCTAssertNil(error);
  XCTAssertEqual(expectedSize, (uint64_t)actualImageBytes.length);
  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingPath]);

  NSString* missingResolvedPath = @"sentinel";
  expectedSize = 0;
  status = [self.repository resolveBlobWithSHA1:pointerBlobSHA1
                                     exportPath:missingPath
                                   resolvedPath:&missingResolvedPath
                                expectedLFSSize:&expectedSize
                                          error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_MissingObject);
  XCTAssertNil(error);
  XCTAssertNil(missingResolvedPath);
  XCTAssertEqual(expectedSize, (uint64_t)actualImageBytes.length);
  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingPath]);

  // 2. Populate local .git/lfs/objects/<aa>/<bb>/<oid> and verify resolution + same-size destination overwrite
  NSString* lfsObjectDir = [[[[self.repository.repositoryPath stringByAppendingPathComponent:@"lfs"]
      stringByAppendingPathComponent:@"objects"]
      stringByAppendingPathComponent:[lfsOID substringWithRange:NSMakeRange(0, 2)]]
      stringByAppendingPathComponent:[lfsOID substringWithRange:NSMakeRange(2, 2)]];
  XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:lfsObjectDir withIntermediateDirectories:YES attributes:nil error:NULL]);
  NSString* lfsObjectPath = [lfsObjectDir stringByAppendingPathComponent:lfsOID];
  XCTAssertTrue([actualImageBytes writeToFile:lfsObjectPath atomically:YES]);

  NSString* resolvedExportPath = [tempDir stringByAppendingPathComponent:@"resolved.png"];
  NSMutableData* staleSameSizeBytes = [NSMutableData dataWithLength:actualImageBytes.length];
  memset(staleSameSizeBytes.mutableBytes, 0x7F, staleSameSizeBytes.length);
  XCTAssertTrue([staleSameSizeBytes writeToFile:resolvedExportPath atomically:YES]);

  status = [self.repository exportBlobWithSHA1:pointerBlobSHA1
                                        toPath:resolvedExportPath
                  resolvingLFSWithExpectedSize:&expectedSize
                          allowPointerFallback:NO
                                         error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqual(expectedSize, (uint64_t)actualImageBytes.length);
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:resolvedExportPath], actualImageBytes);

  // 3. Linked worktree must resolve from the main repository's shared common lfs directory
  NSString* worktreePath = [tempDir stringByAppendingPathComponent:@"linked-worktree"];
  NSString* worktreeOutput = [self runGitCLTWithRepository:self.repository command:@"worktree", @"add", worktreePath, @"topic", nil];
  XCTAssertNotNil(worktreeOutput);
  GCRepository* worktreeRepository = [[GCRepository alloc] initWithExistingLocalRepository:worktreePath error:NULL];
  XCTAssertNotNil(worktreeRepository);
  NSString* worktreeExportPath = [tempDir stringByAppendingPathComponent:@"worktree-resolved.png"];
  status = [worktreeRepository exportBlobWithSHA1:pointerBlobSHA1
                                           toPath:worktreeExportPath
                     resolvingLFSWithExpectedSize:NULL
                             allowPointerFallback:NO
                                            error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:worktreeExportPath], actualImageBytes);
  worktreeRepository = nil;

  // 4. Un-smudged working directory pointer file resolves to cached LFS object
  NSString* resolvedWorkdirPath = nil;
  status = [self.repository resolveWorkingDirectoryFile:@"image.png"
                                        exportDirectory:tempDir
                                           resolvedPath:&resolvedWorkdirPath
                                        expectedLFSSize:&expectedSize
                                                  error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqualObjects([resolvedWorkdirPath pathExtension], @"png");
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:resolvedWorkdirPath], actualImageBytes);

  // 5. Custom relative lfs.storage directory (git-lfs resolves relative to common git dir)
  XCTAssertTrue([self.repository writeConfigOptionForLevel:kGCConfigLevel_Local variable:@"lfs.storage" withValue:@"custom_rel_lfs" error:NULL]);
  status = [self.repository exportBlobWithSHA1:pointerBlobSHA1
                                        toPath:[tempDir stringByAppendingPathComponent:@"custom-missing.png"]
                  resolvingLFSWithExpectedSize:NULL
                          allowPointerFallback:NO
                                         error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_MissingObject);

  NSString* customRelObjectDir = [[[[self.repository.repositoryPath stringByAppendingPathComponent:@"custom_rel_lfs"]
      stringByAppendingPathComponent:@"objects"]
      stringByAppendingPathComponent:[lfsOID substringWithRange:NSMakeRange(0, 2)]]
      stringByAppendingPathComponent:[lfsOID substringWithRange:NSMakeRange(2, 2)]];
  XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:customRelObjectDir withIntermediateDirectories:YES attributes:nil error:NULL]);
  XCTAssertTrue([actualImageBytes writeToFile:[customRelObjectDir stringByAppendingPathComponent:lfsOID] atomically:YES]);
  NSString* customResolvedPath = [tempDir stringByAppendingPathComponent:@"custom-resolved.png"];
  status = [self.repository exportBlobWithSHA1:pointerBlobSHA1
                                        toPath:customResolvedPath
                  resolvingLFSWithExpectedSize:NULL
                          allowPointerFallback:NO
                                         error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:customResolvedPath], actualImageBytes);

  // 6. Zero-copy resolveBlobWithSHA1 returns local LFS object directly without writing exportPath
  NSString* unusedExportPath = [tempDir stringByAppendingPathComponent:@"should-not-exist.png"];
  NSString* directResolvedPath = nil;
  expectedSize = 0;
  status = [self.repository resolveBlobWithSHA1:pointerBlobSHA1
                                     exportPath:unusedExportPath
                                   resolvedPath:&directResolvedPath
                                expectedLFSSize:&expectedSize
                                          error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqual(expectedSize, (uint64_t)actualImageBytes.length);
  XCTAssertEqualObjects(directResolvedPath, [customRelObjectDir stringByAppendingPathComponent:lfsOID]);
  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:unusedExportPath]);

  // 7. Re-exporting over a read-only (0400) temporary file succeeds via atomic replace
  XCTAssertEqual(chmod(resolvedWorkdirPath.fileSystemRepresentation, S_IRUSR), 0);
  NSString* reExportedWorkdirPath = nil;
  status = [self.repository resolveWorkingDirectoryFile:@"image.png"
                                        exportDirectory:tempDir
                                           resolvedPath:&reExportedWorkdirPath
                                        expectedLFSSize:NULL
                                                  error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_Resolved);
  XCTAssertEqualObjects(reExportedWorkdirPath, resolvedWorkdirPath);
  XCTAssertEqualObjects([NSData dataWithContentsOfFile:reExportedWorkdirPath], actualImageBytes);

  // 8. Non-LFS blob exports atomically via resolveBlobWithSHA1
  GCCommit* plainCommit = [self makeCommitWithUpdatedFileAtPath:@"plain.txt" string:@"hello plain blob\n" message:@"Add plain file"];
  XCTAssertNotNil(plainCommit);
  GCDiff* plainDiff = [self.repository diffCommit:plainCommit withCommit:pointerCommit filePattern:nil options:0 maxInterHunkLines:0 maxContextLines:0 error:NULL];
  XCTAssertEqual(plainDiff.deltas.count, 1U);
  GCDiffDelta* plainDelta = plainDiff.deltas.firstObject;
  NSString* plainBlobSHA1 = plainDelta.newFile.SHA1;
  NSString* plainExportPath = [tempDir stringByAppendingPathComponent:@"plain.txt"];
  NSString* plainResolvedPath = nil;
  status = [self.repository resolveBlobWithSHA1:plainBlobSHA1
                                     exportPath:plainExportPath
                                   resolvedPath:&plainResolvedPath
                                expectedLFSSize:NULL
                                          error:&error];
  XCTAssertEqual(status, kGCLFSResolutionStatus_NotLFS);
  XCTAssertEqualObjects(plainResolvedPath, plainExportPath);
  XCTAssertEqualObjects([NSString stringWithContentsOfFile:plainResolvedPath encoding:NSUTF8StringEncoding error:NULL], @"hello plain blob\n");

  [[NSFileManager defaultManager] removeItemAtPath:tempDir error:NULL];
}

@end
