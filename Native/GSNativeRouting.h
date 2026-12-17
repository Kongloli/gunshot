#pragma once
#import <UIKit/UIKit.h>
#import <Photos/Photos.h>

FOUNDATION_EXPORT BOOL GSIsGooglePhotos(void);
FOUNDATION_EXPORT void GSInstallNativeRouting(void);
FOUNDATION_EXPORT BOOL GSNativeRoutingAvailable(void);
FOUNDATION_EXPORT BOOL GSNativeRoutingEnabled(void);
FOUNDATION_EXPORT NSString *GSNativeRoutingAccount(void);
FOUNDATION_EXPORT void GSSetNativeRouting(BOOL enabled, NSString *account);
FOUNDATION_EXPORT NSDictionary *GSNativeRoutingSnapshot(void);

// Initialize real-app defaults (probe-first + auto-relay) without affecting headless unit tests.
FOUNDATION_EXPORT void GSEnsureNativeRoutingDefaults(void);
FOUNDATION_EXPORT BOOL GSNativeRoutingProbeFirstEnabled(void);
FOUNDATION_EXPORT void GSSetNativeRoutingProbeFirst(BOOL enabled);
FOUNDATION_EXPORT BOOL GSNativeRoutingAutoRelayEnabled(void);
FOUNDATION_EXPORT void GSSetNativeRoutingAutoRelay(BOOL enabled);

// Optional cutoff: assets created before this date skip GoToHP and run native lookup only.
FOUNDATION_EXPORT NSDate *GSNativeRoutingCutoff(void);
FOUNDATION_EXPORT void GSSetNativeRoutingCutoff(NSDate *cutoff);
FOUNDATION_EXPORT BOOL GSNativeRoutingSkipsAsset(PHAsset *asset);

// Assets uploaded by GoToHP that native reconcile could not match; prevents re-export loops.
FOUNDATION_EXPORT BOOL GSNativeRoutingUploadedUnmatched(NSString *localID);
FOUNDATION_EXPORT void GSRememberUploadedUnmatched(NSString *localID);
FOUNDATION_EXPORT void GSClearUploadedUnmatched(void);
FOUNDATION_EXPORT NSUInteger GSNativeRoutingUploadedUnmatchedCount(void);

// Persisted assets confirmed missing from the cloud by a guarded native lookup probe.
FOUNDATION_EXPORT BOOL GSNativeRoutingNeedsGoUpload(NSString *localID);
FOUNDATION_EXPORT BOOL GSConsumeNeedsGoUpload(NSString *localID);
FOUNDATION_EXPORT void GSMarkNeedsGoUpload(NSString *localID);
FOUNDATION_EXPORT void GSClearNeedsGoUpload(void);
FOUNDATION_EXPORT NSUInteger GSNeedsGoUploadCount(void);

// Assets explicitly triggered from Google Photos' manual backup actions.
FOUNDATION_EXPORT BOOL GSConsumeManualBackupAsset(NSString *localID);
