#import <Foundation/Foundation.h>
#import <Security/Security.h>

OSStatus ElephantoArchiveCreateAccess(CFArrayRef _Nonnull paths, SecAccessRef _Nullable * _Nonnull access);
OSStatus ElephantoArchiveCopyKey(CFDictionaryRef _Nonnull query, CFTypeRef _Nullable * _Nonnull result);
OSStatus ElephantoArchiveCopyTrustIdentifier(CFArrayRef _Nonnull paths, CFStringRef _Nullable * _Nonnull identifier);
OSStatus ElephantoArchiveDeleteKey(CFDictionaryRef _Nonnull query);
