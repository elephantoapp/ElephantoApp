#import "ArchiveKeychainBridge.h"

// macOS file-based Keychain ACLs allow the app and its separate worker to share a
// key without paid app-group entitlements. TN3137 documents this Keychain family.
// These compatibility calls remain isolated here; background reads must never
// present an authentication dialog, including after an ad-hoc binary changes.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
OSStatus ElephantoArchiveCreateAccess(CFArrayRef paths, SecAccessRef *access) {
    NSMutableArray *trusted = [NSMutableArray array];
    NSMutableArray *partitions = [NSMutableArray array];
    for (NSString *path in (__bridge NSArray *)paths) {
        SecTrustedApplicationRef application = NULL;
        OSStatus status = SecTrustedApplicationCreateFromPath(path.fileSystemRepresentation, &application);
        if (status != errSecSuccess) return status;
        [trusted addObject:(__bridge id)application];
        CFRelease(application);
        SecStaticCodeRef code = NULL;
        status = SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:path], kSecCSDefaultFlags, &code);
        if (status != errSecSuccess) return status;
        CFDictionaryRef information = NULL;
        status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &information);
        CFRelease(code);
        if (status != errSecSuccess) return status;
        NSDictionary *signing = (__bridge NSDictionary *)information;
        NSString *team = signing[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
        NSString *partition = nil;
        if (team.length > 0) {
            // Apple-signed third-party programs are checked against their team
            // partition, including the creator ACL automatically added by macOS.
            partition = [@"teamid:" stringByAppendingString:team];
        } else {
            NSData *hash = signing[(__bridge NSString *)kSecCodeInfoUnique];
            if (hash.length == 0) { CFRelease(information); return errSecCSUnsigned; }
            NSMutableString *digest = [NSMutableString stringWithString:@"cdhash:"];
            for (NSUInteger i = 0; i < hash.length; i++) [digest appendFormat:@"%02x", ((const unsigned char *)hash.bytes)[i]];
            partition = digest;
        }
        if (![partitions containsObject:partition]) [partitions addObject:partition];
        CFRelease(information);
    }
    if (trusted.count == 0) return errSecParam;
    OSStatus status = SecAccessCreate(CFSTR("Elephanto scheduled archive key"), (__bridge CFArrayRef)trusted, access);
    if (status != errSecSuccess) return status;
    // The decrypt ACL still limits access to the app and worker designated
    // requirements. The additional partition check uses their signing team
    // (or exact ad-hoc hashes), never apple:, apple-tool: or all applications.
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"Partitions": partitions}
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    if (data == nil) { CFRelease(*access); *access = NULL; return errSecParam; }
    // The public ACL API encodes the partition XML as hex in its description,
    // matching Apple's security tool; a raw XML string is not a valid partition ACL.
    NSMutableString *description = [NSMutableString string];
    for (NSUInteger i = 0; i < data.length; i++) [description appendFormat:@"%02x", ((const unsigned char *)data.bytes)[i]];
    SecACLRef partitionACL = NULL;
    status = SecACLCreateWithSimpleContents(*access, NULL, (__bridge CFStringRef)description, 0, &partitionACL);
    if (status == errSecSuccess) {
        status = SecACLUpdateAuthorizations(partitionACL, (__bridge CFArrayRef)@[(__bridge NSString *)kSecACLAuthorizationPartitionID]);
        CFRelease(partitionACL);
    }
    if (status != errSecSuccess) { CFRelease(*access); *access = NULL; }
    return status;
}
OSStatus ElephantoArchiveCopyKey(CFDictionaryRef query, CFTypeRef *result) {
    // SecItem's UI flags alone do not suppress legacy file-Keychain prompts.
    Boolean previous = true;
    OSStatus status = SecKeychainGetUserInteractionAllowed(&previous);
    if (status != errSecSuccess) return status;
    status = SecKeychainSetUserInteractionAllowed(false);
    if (status != errSecSuccess) return status;
    CFMutableDictionaryRef request = CFDictionaryCreateMutableCopy(NULL, 0, query);
    CFDictionarySetValue(request, kSecUseAuthenticationUI, kSecUseAuthenticationUIFail);
    status = SecItemCopyMatching(request, result);
    CFRelease(request);
    SecKeychainSetUserInteractionAllowed(previous);
    return status;
}
OSStatus ElephantoArchiveDeleteKey(CFDictionaryRef query) {
    CFMutableDictionaryRef request = CFDictionaryCreateMutableCopy(NULL, 0, query);
    CFDictionarySetValue(request, kSecReturnRef, kCFBooleanTrue);
    CFDictionarySetValue(request, kSecMatchLimit, kSecMatchLimitOne);
    CFTypeRef item = NULL;
    OSStatus status = ElephantoArchiveCopyKey(request, &item);
    CFRelease(request);
    if (status != errSecSuccess) return status;
    Boolean previous = true;
    status = SecKeychainGetUserInteractionAllowed(&previous);
    if (status == errSecSuccess) status = SecKeychainSetUserInteractionAllowed(false);
    if (status == errSecSuccess) {
        // File-Keychain item references allow revocation even when an older
        // binary's partition blocks decryption. Never prompt in Lock.
        status = SecKeychainItemDelete((SecKeychainItemRef)item);
        SecKeychainSetUserInteractionAllowed(previous);
    }
    CFRelease(item);
    return status;
}
// Ad-hoc designated requirements change on rebuild. Scope the approved entry
// to both binaries; the old entry and its restrictive partition stay intact.
OSStatus ElephantoArchiveCopyTrustIdentifier(CFArrayRef paths, CFStringRef *identifier) {
    NSMutableArray *identities = [NSMutableArray array];
    for (NSString *path in (__bridge NSArray *)paths) {
        SecStaticCodeRef code = NULL;
        OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:path], kSecCSDefaultFlags, &code);
        if (status != errSecSuccess) return status;
        CFDictionaryRef information = NULL;
        status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &information);
        CFRelease(code);
        if (status != errSecSuccess) return status;
        NSData *hash = ((__bridge NSDictionary *)information)[(__bridge NSString *)kSecCodeInfoUnique];
        if (hash.length == 0) { CFRelease(information); return errSecCSUnsigned; }
        NSMutableString *digest = [NSMutableString string];
        for (NSUInteger i = 0; i < hash.length; i++) [digest appendFormat:@"%02x", ((const unsigned char *)hash.bytes)[i]];
        [identities addObject:digest];
        CFRelease(information);
    }
    if (identities.count == 0) return errSecParam;
    *identifier = CFBridgingRetain([[identities sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@":"]);
    return errSecSuccess;
}
#pragma clang diagnostic pop
