#import "../Shared/GSPhotosCompatibility.h"
#import "../Shared/GSLocalization.h"
#import "GSNativeRouting.h"
#import "../Media/GSExporter.h"
#import "../Shared/IPCProtocol.h"
#import "GSBackupRequests.h"
#import "GSNativeAccount.h"
#import <objc/runtime.h>
#import <objc/message.h>

// Explicit backup UI actions shared by the audited host profiles.
static BOOL GSInstalled;
static BOOL GSAutoRelayEnabled;
static NSString *const GSEnabledKey = @"dev.tqmane.gunshot.routeManualBackup";
static NSString *const GSAccountKey = @"dev.tqmane.gunshot.routeAccount";
static NSString *const GSProbeFirstKey = @"dev.tqmane.gunshot.routeProbeFirst";
static NSString *const GSProbeFirstInitKey = @"dev.tqmane.gunshot.routeProbeFirstInitialized";
static NSString *const GSCutoffKey = @"dev.tqmane.gunshot.routeCutoff";
static NSString *const GSUploadedKey = @"dev.tqmane.gunshot.uploadedUnmatched";
static NSString *const GSNeedsGoKey = @"dev.tqmane.gunshot.needsGoUpload";
static const NSUInteger GSTrackedAssetLimit = 5000;
static const NSUInteger GSManualAssetLimit = 1000;

static void (*GSBackupOriginal)(id, SEL, id);
static void (*GSGridBackupOriginal)(id, SEL, id);
static dispatch_queue_t GSImportQueue;
static NSObject *GSImportLock;
static NSMutableDictionary *GSImportStatus;
static NSMutableOrderedSet<NSString *> *GSNeedsGoUpload;
static BOOL GSNeedsGoLoaded;
static NSMutableOrderedSet<NSString *> *GSManualBackupIDs;

static void GSInitializeImport(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        GSImportQueue =
            dispatch_queue_create("dev.tqmane.gunshot.native-import", DISPATCH_QUEUE_SERIAL);
        GSImportLock = [NSObject new];
        GSImportStatus = [@{@"actions" : @0, @"queued" : @0, @"failed" : @0} mutableCopy];
        GSNeedsGoUpload = [NSMutableOrderedSet orderedSet];
        GSManualBackupIDs = [NSMutableOrderedSet orderedSet];
    });
}
static void GSEnsureNeedsGoLoadedLocked(void) {
    if (GSNeedsGoLoaded) {
        return;
    }
    GSNeedsGoLoaded = YES;
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:GSNeedsGoKey];
    if ([saved isKindOfClass:NSArray.class]) {
        for (id item in saved) {
            if ([item isKindOfClass:NSString.class] && [(NSString *)item length]) {
                [GSNeedsGoUpload addObject:item];
            }
        }
    }
}
static void GSSaveNeedsGoLocked(void) {
    if (GSNeedsGoUpload.count) {
        [NSUserDefaults.standardUserDefaults setObject:GSNeedsGoUpload.array forKey:GSNeedsGoKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:GSNeedsGoKey];
    }
}
static void GSImportResult(NSString *error, NSUInteger queued) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSImportStatus[@"queued"] = @([GSImportStatus[@"queued"] unsignedIntegerValue] + queued);
        if (error) {
            GSImportStatus[@"failed"] = @([GSImportStatus[@"failed"] unsignedIntegerValue] + 1);
            GSImportStatus[@"lastError"] = error;
        } else {
            [GSImportStatus removeObjectForKey:@"lastError"];
        }
    }
}
NSDictionary *GSNativeRoutingSnapshot(void) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        NSMutableDictionary *s = [GSImportStatus mutableCopy];
        s[@"presentation"] = @"silent";
        return s;
    }
}
BOOL GSIsGooglePhotos(void) {
    return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleExecutable"]
        isEqualToString:@"GooglePhotos"];
}
BOOL GSNativeRoutingAvailable(void) {
    return GSInstalled || GSBackupRequestsAvailable();
}
BOOL GSNativeRoutingEnabled(void) {
    return GSNativeRoutingAvailable() &&
           [NSUserDefaults.standardUserDefaults boolForKey:GSEnabledKey];
}
NSString *GSNativeRoutingAccount(void) {
    return [NSUserDefaults.standardUserDefaults stringForKey:GSAccountKey];
}
void GSSetNativeRouting(BOOL enabled, NSString *account) {
    [NSUserDefaults.standardUserDefaults setObject:account ?: @"" forKey:GSAccountKey];
    [NSUserDefaults.standardUserDefaults setBool:enabled && GSNativeRoutingAvailable()
                                          forKey:GSEnabledKey];
    if (!enabled) {
        GSClearNeedsGoUpload();
    }
}
void GSEnsureNativeRoutingDefaults(void) {
    GSAutoRelayEnabled = YES;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults boolForKey:GSProbeFirstInitKey]) {
        [defaults setBool:YES forKey:GSProbeFirstInitKey];
        [defaults setBool:YES forKey:GSProbeFirstKey];
    }
}
BOOL GSNativeRoutingProbeFirstEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:GSProbeFirstKey];
}
void GSSetNativeRoutingProbeFirst(BOOL enabled) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:YES forKey:GSProbeFirstInitKey];
    [defaults setBool:enabled forKey:GSProbeFirstKey];
    if (!enabled) {
        GSClearNeedsGoUpload();
    }
}
BOOL GSNativeRoutingAutoRelayEnabled(void) {
    return GSAutoRelayEnabled;
}
void GSSetNativeRoutingAutoRelay(BOOL enabled) {
    GSAutoRelayEnabled = enabled;
}
NSDate *GSNativeRoutingCutoff(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:GSCutoffKey];
    return [value isKindOfClass:NSDate.class] ? value : nil;
}
void GSSetNativeRoutingCutoff(NSDate *cutoff) {
    if (cutoff) {
        [NSUserDefaults.standardUserDefaults setObject:cutoff forKey:GSCutoffKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:GSCutoffKey];
    }
    GSClearUploadedUnmatched();
    GSClearNeedsGoUpload();
}
// Assets without a creation date are never skipped, so nothing is silently dropped.
BOOL GSNativeRoutingSkipsAsset(PHAsset *asset) {
    NSDate *cutoff = GSNativeRoutingCutoff();
    NSDate *created = [asset isKindOfClass:PHAsset.class] ? asset.creationDate : nil;
    return cutoff && created && [created compare:cutoff] == NSOrderedAscending;
}
BOOL GSNativeRoutingUploadedUnmatched(NSString *localID) {
    if (!localID.length) {
        return NO;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        NSArray *ids = [NSUserDefaults.standardUserDefaults stringArrayForKey:GSUploadedKey];
        return [ids containsObject:localID];
    }
}
void GSRememberUploadedUnmatched(NSString *localID) {
    if (!localID.length) {
        return;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        NSMutableArray *ids =
            [[NSUserDefaults.standardUserDefaults stringArrayForKey:GSUploadedKey] mutableCopy]
                ?: [NSMutableArray array];
        if ([ids containsObject:localID]) {
            return;
        }
        [ids addObject:localID];
        if (ids.count > GSTrackedAssetLimit) {
            [ids removeObjectsInRange:NSMakeRange(0, ids.count - GSTrackedAssetLimit)];
        }
        [NSUserDefaults.standardUserDefaults setObject:ids forKey:GSUploadedKey];
    }
}
void GSClearUploadedUnmatched(void) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:GSUploadedKey];
    }
}
NSUInteger GSNativeRoutingUploadedUnmatchedCount(void) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        return [NSUserDefaults.standardUserDefaults stringArrayForKey:GSUploadedKey].count;
    }
}
BOOL GSNativeRoutingNeedsGoUpload(NSString *localID) {
    if (!localID.length) {
        return NO;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSEnsureNeedsGoLoadedLocked();
        return [GSNeedsGoUpload containsObject:localID];
    }
}
BOOL GSConsumeNeedsGoUpload(NSString *localID) {
    if (!localID.length) {
        return NO;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSEnsureNeedsGoLoadedLocked();
        if (![GSNeedsGoUpload containsObject:localID]) {
            return NO;
        }
        [GSNeedsGoUpload removeObject:localID];
        GSSaveNeedsGoLocked();
        return YES;
    }
}
void GSMarkNeedsGoUpload(NSString *localID) {
    if (!localID.length) {
        return;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSEnsureNeedsGoLoadedLocked();
        if ([GSNeedsGoUpload containsObject:localID]) {
            [GSNeedsGoUpload removeObject:localID];
        }
        [GSNeedsGoUpload addObject:localID];
        while (GSNeedsGoUpload.count > GSTrackedAssetLimit) {
            [GSNeedsGoUpload removeObjectAtIndex:0];
        }
        GSSaveNeedsGoLocked();
    }
}
void GSClearNeedsGoUpload(void) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSNeedsGoLoaded = YES;
        [GSNeedsGoUpload removeAllObjects];
        GSSaveNeedsGoLocked();
    }
}
NSUInteger GSNeedsGoUploadCount(void) {
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSEnsureNeedsGoLoadedLocked();
        return GSNeedsGoUpload.count;
    }
}
static void GSRecordManualAssets(id localAssets) {
    if (![localAssets isKindOfClass:NSArray.class] && ![localAssets isKindOfClass:NSSet.class]) {
        return;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        NSMutableArray *unmatched =
            [[NSUserDefaults.standardUserDefaults stringArrayForKey:GSUploadedKey] mutableCopy];
        BOOL unmatchedChanged = NO;
        for (id item in localAssets) {
            PHAsset *asset = nil;
            if ([item isKindOfClass:PHAsset.class]) {
                asset = item;
            } else if ([item isKindOfClass:NSClassFromString(@"PHSLocalAsset")]) {
                if (((BOOL(*)(id, SEL))objc_msgSend)(item, NSSelectorFromString(@"isLocked"))) {
                    continue;
                }
                asset = ((id(*)(id, SEL))objc_msgSend)(item, NSSelectorFromString(@"phAsset"));
            }
            NSString *localID = [asset isKindOfClass:PHAsset.class] ? asset.localIdentifier : nil;
            if (!localID.length) {
                continue;
            }
            if ([GSManualBackupIDs containsObject:localID]) {
                [GSManualBackupIDs removeObject:localID];
            }
            [GSManualBackupIDs addObject:localID];
            while (GSManualBackupIDs.count > GSManualAssetLimit) {
                [GSManualBackupIDs removeObjectAtIndex:0];
            }
            if (unmatched && [unmatched containsObject:localID]) {
                [unmatched removeObject:localID];
                unmatchedChanged = YES;
            }
        }
        if (unmatchedChanged) {
            [NSUserDefaults.standardUserDefaults setObject:unmatched forKey:GSUploadedKey];
        }
    }
}
BOOL GSConsumeManualBackupAsset(NSString *localID) {
    if (!localID.length) {
        return NO;
    }
    GSInitializeImport();
    @synchronized(GSImportLock) {
        if (![GSManualBackupIDs containsObject:localID]) {
            return NO;
        }
        [GSManualBackupIDs removeObject:localID];
        return YES;
    }
}
// Called on the import worker, including after potentially slow iCloud export.
static BOOL GSImportAuthorized(NSString *account, NSString *identity) {
    __block BOOL authorized = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        authorized = GSNativeRoutingEnabled() && [GSNativeRoutingAccount() isEqual:account] &&
                     GSNativeIdentityMatches(identity);
    });
    return authorized && [GSRequest(@{@"op" : @"accounts"}, nil)[@"selected"] isEqual:account];
}
static void GSRoute(id localAssets) {
    NSMutableArray *assets = [NSMutableArray array];
    BOOL valid =
        [localAssets isKindOfClass:NSArray.class] || [localAssets isKindOfClass:NSSet.class];
    if (valid) {
        for (id local in localAssets) {
            PHAsset *asset = nil;
            if ([local isKindOfClass:PHAsset.class]) {
                asset = local;
            } else if ([local isKindOfClass:NSClassFromString(@"PHSLocalAsset")]) {
                if (((BOOL(*)(id, SEL))objc_msgSend)(local, NSSelectorFromString(@"isLocked"))) {
                    valid = NO;
                    break;
                }
                asset = ((id(*)(id, SEL))objc_msgSend)(local, NSSelectorFromString(@"phAsset"));
            }
            if (![asset isKindOfClass:PHAsset.class]) {
                valid = NO;
                break;
            }
            [assets addObject:asset];
        }
    }
    // Import silently; report failures in settings without native fallback.
    GSInitializeImport();
    @synchronized(GSImportLock) {
        GSImportStatus[@"actions"] = @([GSImportStatus[@"actions"] unsignedIntegerValue] + 1);
    }
    if (!valid || !assets.count) {
        GSImportResult(@"The selected photos could not be retrieved.", 0);
        return;
    }
    NSString *account = [GSNativeRoutingAccount() copy];
    NSArray *selection = [assets copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *native = GSNativeAccountSummary();
        NSString *identity = native[@"identifier"];
        if (![account isEqual:native[@"email"]] || !GSNativeIdentityMatches(identity)) {
            GSImportResult(@"The signed-in account does not match the upload destination.", 0);
            return;
        }
        dispatch_async(GSImportQueue, ^{
            @autoreleasepool {
                NSError *error = nil;
                NSDictionary *accounts = GSRequest(@{@"op" : @"accounts"}, &error);
                if (!account.length || ![accounts[@"selected"] isEqual:account]) {
                    GSImportResult(
                        @"The destination has changed. Check the backup integration settings.", 0);
                    return;
                }
                NSDictionary *options = GSRequest(@{@"op" : @"options"}, &error);
                NSUInteger queued = 0;
                for (PHAsset *asset in selection) {
                    @autoreleasepool {
                        if (error || !options) {
                            break;
                        }
                        if (!GSImportAuthorized(account, identity)) {
                            error = [NSError errorWithDomain:@"GoToHP.Import" code:1 userInfo:nil];
                            break;
                        }
                        NSURL *dir = [NSURL
                            fileURLWithPath:[NSTemporaryDirectory()
                                                stringByAppendingPathComponent:NSUUID.UUID
                                                                                   .UUIDString]
                                isDirectory:YES];
                        BOOL created = [NSFileManager.defaultManager
                                   createDirectoryAtURL:dir
                            withIntermediateDirectories:YES
                                             attributes:@{
                                                 NSFilePosixPermissions : @0700
                                             }
                                                  error:&error];
                        NSArray *files = created ? GSExportAsset(asset, dir, &error) : nil;
                        NSString *job = files && GSImportAuthorized(account, identity)
                                            ? GSImportFiles(files, account, options[@"quality"],
                                                            asset.creationDate, &error)
                                            : nil;
                        [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
                        if (!job) {
                            if (!error) {
                                error = [NSError errorWithDomain:@"GoToHP.Import"
                                                            code:2
                                                        userInfo:nil];
                            }
                            break;
                        }
                        queued++;
                    }
                }
                GSImportResult(
                    queued == selection.count
                        ? nil
                        : @"Could not add photos to the queue. Check the account and photo access.",
                    queued);
            }
        });
    });
}
static void GSBackup(id object, SEL selector, id assets) {
    if (!GSNativeRoutingEnabled()) {
        GSBackupOriginal(object, selector, assets);
        return;
    }
    // Preserve the native scheduler; the shared request hook handles the transfer.
    if (GSBackupRequestsAvailable()) {
        GSRecordManualAssets(assets);
        GSBackupOriginal(object, selector, assets);
        return;
    }
    GSRoute(assets);
}
static void GSGridBackup(id object, SEL selector, id assets) {
    if (!GSNativeRoutingEnabled()) {
        GSGridBackupOriginal(object, selector, assets);
        return;
    }
    if (GSBackupRequestsAvailable()) {
        GSRecordManualAssets(assets);
        GSGridBackupOriginal(object, selector, assets);
        return;
    }
    GSRoute(assets);
}
void GSInstallNativeRouting(void) {
    GSInstallBackupRequests();
    // Called on the main thread when installing the app's GoToHP launcher.
    if (GSInstalled || !GSIsGooglePhotos() || !GSPhotosHostSupported()) {
        return;
    }
    Class behavior = NSClassFromString(@"PHSBackupActionBehaviorImpl");
    Class grid = NSClassFromString(@"PHSActionsGridModel");
    Class local = NSClassFromString(@"PHSLocalAsset");
    SEL selector = NSSelectorFromString(@"backupLocalAssets:");
    Method a = class_getInstanceMethod(behavior, selector),
           b = class_getInstanceMethod(grid, selector);
    Method asset = class_getInstanceMethod(local, NSSelectorFromString(@"phAsset"));
    Method locked = class_getInstanceMethod(local, NSSelectorFromString(@"isLocked"));
    if (!a || !b || !asset || !locked || strcmp(method_getTypeEncoding(a), "v24@0:8@16") ||
        strcmp(method_getTypeEncoding(b), "v24@0:8@16") ||
        strcmp(method_getTypeEncoding(asset), "@16@0:8") ||
        strcmp(method_getTypeEncoding(locked), "B16@0:8")) {
        return;
    }
    GSBackupOriginal = (void *)method_setImplementation(a, (IMP)GSBackup);
    GSGridBackupOriginal = (void *)method_setImplementation(b, (IMP)GSGridBackup);
    GSInstalled = YES;
}
