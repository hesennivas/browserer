// The seam between the menu bar app and libBrowsererUpdates.dylib, which wraps Sparkle.
//
// The app loads the library with dlopen once launch has settled, so loading Sparkle (about 6 ms of
// dyld and Objective-C setup when it was linked) never delays the first picker. Objective-C
// protocols are shared by name at runtime, so both images can use them without sharing Swift types.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The app's side. Every method is called on the main thread.
NS_SWIFT_UI_ACTOR @protocol BRUpdaterHost <NSObject>

/// Whether Sparkle may show a scheduled update in its own window. When this returns NO, the host
/// shows a reminder instead and is told with `updaterDidFindUpdateForReminder:`.
- (BOOL)updaterMayShowScheduledUpdate;

/// A scheduled check found `version`, which waits for the user.
- (void)updaterDidFindUpdateForReminder:(NSString *)version;

/// The user looked at the update or acted on it: the reminder can go.
- (void)updaterUpdateDidReceiveUserAttention;

/// The update session ended (skipped, dismissed, installed or failed).
- (void)updaterWillFinishUpdateSession;

/// `version` was downloaded automatically. Calling `installNow` installs it and relaunches.
/// Otherwise it installs when the app quits.
- (void)updaterWillInstallUpdateOnQuit:(NSString *)version installNow:(void (^)(void))installNow;

/// The app is about to quit so the update can be installed and the app relaunched.
- (void)updaterWillRelaunchApplication;

/// Automatic installs were turned on or off in Sparkle's own update alert.
- (void)updaterAutomaticallyDownloadsUpdatesDidChange:(BOOL)automaticallyDownloadsUpdates;

@end

/// The library's side, implemented by the class named `BRSparkleUpdater`. Main thread only.
NS_SWIFT_UI_ACTOR @protocol BRUpdater <NSObject>

- (instancetype)initWithHost:(id<BRUpdaterHost>)host;

/// Starts the updater: loads its settings and schedules checks.
- (BOOL)startAndReturnError:(NSError **)error;

@property (nonatomic) BOOL automaticallyChecksForUpdates;
@property (nonatomic) BOOL automaticallyDownloadsUpdates;

/// NO while a check or a download is under way.
@property (nonatomic, readonly) BOOL canCheckForUpdates;

/// A user-initiated check that shows its result, including an update a reminder points to.
- (void)checkForUpdates;

@end

NS_ASSUME_NONNULL_END
