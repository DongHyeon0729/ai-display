// System calls that Apple does not publish. A macOS update can change them; test/run.sh shows whether they still work.
#import <Cocoa/Cocoa.h>
#include <servers/bootstrap.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)hertz;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

@interface NSWorkspaceOpenConfiguration (Private)
- (void)_setAdditionalLSOpenOptions:(NSDictionary *)options;
@end
extern const CFStringRef _kLSOpenOptionStopProcessKey, _kLSOpenOptionLaunchWithoutRestoringStateKey;

// The record that macOS keeps of each running app.
typedef const struct __LSASN *LSASNRef;
extern const CFStringRef _kLSApplicationHasSignalledItIsReadyKey, _kLSLaunchEventRecordTimeKey, _kLSLaunchedInQuarantineKey, _kLSApplicationDesiresAttentionKey;
LSASNRef _LSASNCreateWithPid(CFAllocatorRef allocator, pid_t pid);
OSStatus _LSSetApplicationInformationItem(int session, LSASNRef app, CFStringRef key, CFTypeRef value, CFDictionaryRef *result);
static inline OSStatus SetRecord(pid_t pid, CFStringRef key, CFTypeRef value) {
  LSASNRef app = _LSASNCreateWithPid(NULL, pid);
  if (!app) return procNotFound;
  OSStatus result = _LSSetApplicationInformationItem(-2, app, key, value, NULL);
  CFRelease(app);
  return result;
}

// The app that a process works for: itself, or the app that started it or uses it as a service.
pid_t responsibility_get_pid_responsible_for_pid(pid_t pid);

int sandbox_check(pid_t pid, const char *operation, int type, ...);
static inline bool InSandbox(void) { return sandbox_check(getpid(), NULL, 0) != 0; }

int CGSMainConnectionID(void);
CFArrayRef CGSCopyManagedDisplaySpaces(int connection);
CFArrayRef CGSCopySpacesForWindows(int connection, int mask, CFArrayRef windows);
CGError SLSWindowIsOrderedIn(int connection, CGWindowID window, bool *open);
// Opens all windows of a process on one desktop, and moves the ones it already has. 0 ends that.
CGError SLSProcessAssignToSpace(int connection, pid_t pid, uint64_t space);
CGError _SLPSGetFrontProcess(ProcessSerialNumber *process);
CGError _SLPSSetFrontProcessWithOptions(const ProcessSerialNumber *process, CGWindowID window, uint32_t options);

// Swift cannot call the old process functions, so these two stay in C.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static inline pid_t FrontProcess(void) {
  ProcessSerialNumber process;
  pid_t pid = 0;
  return _SLPSGetFrontProcess(&process) == 0 && GetProcessPID(&process, &pid) == 0 ? pid : 0;
}
// Gives an app the front and the keyboard. With a window number the windows stay in their order, without one those of the app go on top.
static inline void BringToFront(pid_t pid, CGWindowID window) {
  ProcessSerialNumber process;
  if (GetProcessForPID(pid, &process) == 0) _SLPSSetFrontProcessWithOptions(&process, window, 0x200);
}
#pragma clang diagnostic pop
