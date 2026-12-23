#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Vision/Vision.h>
#import <sys/clonefile.h>
#import <sys/stat.h>
#import "launcher.h"

extern void *blood_mac_nswindow(uint64_t host);

static NSString *const SEPARATOR = @"\x1f";
static int g_pipe[2] = { -1, -1 };
static NSMutableArray<NSData *> *g_events;
static NSData *g_text;

NSString *bl_string(const uint8_t *bytes, uint64_t len) {
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
}

uint64_t bl_return(NSString *text) {
    g_text = [text dataUsingEncoding:NSUTF8StringEncoding];
    return g_text.length;
}

uint64_t bl_text(uint8_t *out, uint64_t cap) {
    NSUInteger n = MIN(g_text.length, cap);
    memcpy(out, g_text.bytes, n);
    return n;
}

void bl_emit(NSArray<NSString *> *fields) {
    NSData *data = [[fields componentsJoinedByString:SEPARATOR] dataUsingEncoding:NSUTF8StringEncoding];
    @synchronized(SEPARATOR) {
        if (!g_events) g_events = [NSMutableArray new];
        [g_events addObject:data];
    }
    char byte = 1;
    if (g_pipe[1] >= 0) (void)write(g_pipe[1], &byte, 1);
}

int32_t bl_events(void) {
    if (g_pipe[0] < 0 && pipe(g_pipe) == 0) {
        for (int i = 0; i < 2; i++) {
            fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
            fcntl(g_pipe[i], F_SETFD, FD_CLOEXEC);
        }
    }
    return g_pipe[0];
}

uint64_t bl_next_event(void) {
    @synchronized(SEPARATOR) {
        if (g_events.count == 0) {
            char drain[64];
            while (g_pipe[0] >= 0 && read(g_pipe[0], drain, sizeof drain) > 0) {}
            return 0;
        }
        g_text = g_events.firstObject;
        [g_events removeObjectAtIndex:0];
        return g_text.length;
    }
}

NSString *bl_resource(NSString *name) {
    static NSString *root;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bundle = NSBundle.mainBundle.resourcePath;
        const char *override = getenv("BLOOD_LAUNCHER_RESOURCES");
        if (override) root = @(override);
        else if ([NSFileManager.defaultManager fileExistsAtPath:[bundle stringByAppendingPathComponent:@"shaders.metal"]]) root = bundle;
        else root = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"Support"];
    });
    return [root stringByAppendingPathComponent:name];
}

uint64_t bl_resource_path(const uint8_t *name, uint64_t len) {
    @autoreleasepool { return bl_return(bl_resource(bl_string(name, len))); }
}

static NSString *const PRODUCT = @"Blood Launcher";

@interface BloodLauncherTarget : NSObject
@end

@implementation BloodLauncherTarget
- (void)menu:(NSMenuItem *)item {
    bl_emit(@[ @"menu", item.representedObject ]);
}
- (void)reopen:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    bl_emit(@[ @"reopen" ]);
}
@end

static BloodLauncherTarget *g_target;

uint64_t bl_open(uint64_t host) {
    @autoreleasepool {
        NSWindow *window = (__bridge NSWindow *)blood_mac_nswindow(host);
        if (!window) return 0;
        window.opaque = NO;
        window.backgroundColor = NSColor.clearColor;
        window.hasShadow = NO;
        window.animationBehavior = NSWindowAnimationBehaviorNone;
        window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
        window.movable = NO;
        window.level = NSPopUpMenuWindowLevel;
        for (NSView *view in window.contentView.subviews) {
            if (![view.layer isKindOfClass:CAMetalLayer.class]) view.hidden = YES;
            else view.layer.opaque = NO;
        }
        window.contentView.layer.backgroundColor = NSColor.clearColor.CGColor;
        window.contentView.layer.cornerRadius = 0;
        window.contentView.layer.borderWidth = 0;
        if (!g_target) g_target = [BloodLauncherTarget new];
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_target andSelector:@selector(reopen:reply:) forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
        return 1;
    }
}

static NSStatusItem *g_status;

uint64_t bl_menu(const uint8_t *bytes, uint64_t len) {
    @autoreleasepool {
        if (!g_target) g_target = [BloodLauncherTarget new];
        if (!g_status) {
            g_status = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
            NSImage *image = [[NSImage alloc] initWithContentsOfFile:bl_resource(@"Return@2x.png")];
            image.size = NSMakeSize(20, 18);
            image.template = YES;
            g_status.button.image = image;
            g_status.button.toolTip = PRODUCT;
        }
        NSMenu *root = [NSMenu new], *current = root;
        root.autoenablesItems = NO;
        for (NSString *line in [bl_string(bytes, len) componentsSeparatedByString:@"\n"]) {
            NSArray<NSString *> *f = [line componentsSeparatedByString:SEPARATOR];
            if (f.count < 3) {
                if ([line isEqualToString:@"-"]) [current addItem:NSMenuItem.separatorItem];
                if ([line isEqualToString:@"<"]) current = root;
                continue;
            }
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:f[1] action:nil keyEquivalent:@""];
            if ([f[2] isEqualToString:@">"]) {
                NSMenu *sub = [NSMenu new];
                sub.autoenablesItems = NO;
                item.submenu = sub;
                [current addItem:item];
                current = sub;
                continue;
            }
            item.representedObject = f[0];
            item.enabled = ![f[2] isEqualToString:@"disabled"];
            if (item.enabled) {
                item.target = g_target;
                item.action = @selector(menu:);
            }
            item.state = [f[2] isEqualToString:@"on"] ? NSControlStateValueOn : NSControlStateValueOff;
            [current addItem:item];
        }
        g_status.menu = root;
        return 1;
    }
}

static EventHotKeyRef g_hotkeys[8];
extern OSStatus CopySymbolicHotKeys(CFArrayRef *out);

static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *data) {
    (void)next;
    (void)data;
    EventHotKeyID id;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id) != noErr) return eventNotHandledErr;
    if (id.signature != 'BlLa') return eventNotHandledErr;
    bl_emit(@[ @"hotkey", [NSString stringWithFormat:@"%u", id.id] ]);
    return noErr;
}

static bool disabled_symbolic(uint32_t code, uint32_t mods) {
    CFArrayRef array = NULL;
    if (CopySymbolicHotKeys(&array) != noErr) return false;
    bool disabled = false;
    for (NSDictionary *key in CFBridgingRelease(array)) {
        if ([key[(id)kHISymbolicHotKeyCode] unsignedIntValue] != code || [key[(id)kHISymbolicHotKeyModifiers] unsignedIntValue] != mods) continue;
        if ([key[(id)kHISymbolicHotKeyEnabled] boolValue]) return false;
        disabled = true;
    }
    return disabled;
}

int32_t bl_hotkey(uint64_t id, uint64_t code, uint64_t mods) {
    if (id >= 8) return -1;
    static bool installed;
    if (!installed) {
        EventTypeSpec type = { kEventClassKeyboard, kEventHotKeyPressed };
        InstallEventHandler(GetApplicationEventTarget(), on_hotkey, 1, &type, NULL, NULL);
        installed = true;
    }
    EventHotKeyID key = { 'BlLa', (UInt32)id };
    OSStatus status = RegisterEventHotKey((UInt32)code, (UInt32)mods, key, GetApplicationEventTarget(), kEventHotKeyExclusive, &g_hotkeys[id]);
    if (status == eventHotKeyExistsErr && disabled_symbolic((uint32_t)code, (uint32_t)mods)) {
        status = RegisterEventHotKey((UInt32)code, (UInt32)mods, key, GetApplicationEventTarget(), 0, &g_hotkeys[id]);
    }
    return status;
}

uint64_t bl_hotkeys_clear(void) {
    for (int i = 0; i < 8; i++) {
        if (g_hotkeys[i]) UnregisterEventHotKey(g_hotkeys[i]);
        g_hotkeys[i] = NULL;
    }
    return 1;
}

uint64_t bl_watch_app(const uint8_t *bytes, uint64_t len) {
    @autoreleasepool {
        NSString *bundle = bl_string(bytes, len);
        static id token;
        if (!token) {
            token = [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
                NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
                if ([app.bundleIdentifier isEqualToString:bundle]) bl_emit(@[ @"quit" ]);
            }];
        }
        return [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].count;
    }
}

static void on_folders(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    bl_emit(@[ @"folders" ]);
}

uint64_t bl_watch_folders(const uint8_t *bytes, uint64_t len) {
    @autoreleasepool {
        static FSEventStreamRef stream;
        if (stream) return 1;
        NSArray *folders = [bl_string(bytes, len) componentsSeparatedByString:@"\n"];
        stream = FSEventStreamCreate(NULL, on_folders, NULL, (__bridge CFArrayRef)folders, kFSEventStreamEventIdSinceNow, 1, kFSEventStreamCreateFlagWatchRoot);
        if (!stream) return 0;
        FSEventStreamSetDispatchQueue(stream, dispatch_queue_create("folders", DISPATCH_QUEUE_SERIAL));
        return FSEventStreamStart(stream);
    }
}

static pid_t g_target_pid;

uint64_t bl_desktop(float *out, uint64_t count) {
    if (count < 4) return 0;
    @autoreleasepool {
        g_target_pid = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
        NSPoint mouse = NSEvent.mouseLocation;
        NSScreen *screen = NSScreen.screens.firstObject;
        for (NSScreen *s in NSScreen.screens) {
            if (NSMouseInRect(mouse, s.frame, NO)) screen = s;
        }
        NSRect f = screen ? screen.frame : NSMakeRect(0, 0, 1440, 900);
        out[0] = f.origin.x;
        out[1] = f.origin.y;
        out[2] = f.size.width;
        out[3] = f.size.height;
        NSMutableArray *running = [NSMutableArray new];
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if (app.bundleURL.path) [running addObject:app.bundleURL.path];
        }
        return bl_return([running componentsJoinedByString:@"\n"]);
    }
}

static bool trusted(void) {
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES });
}

static bool ax_rect(AXUIElementRef window, CGRect *out) {
    CFTypeRef position = NULL, size = NULL;
    bool ok = AXUIElementCopyAttributeValue(window, kAXPositionAttribute, &position) == kAXErrorSuccess
        && AXUIElementCopyAttributeValue(window, kAXSizeAttribute, &size) == kAXErrorSuccess
        && AXValueGetValue(position, kAXValueCGPointType, &out->origin)
        && AXValueGetValue(size, kAXValueCGSizeType, &out->size);
    if (position) CFRelease(position);
    if (size) CFRelease(size);
    return ok;
}

static AXError ax_set(AXUIElementRef window, CFStringRef name, AXValueType type, const void *value) {
    AXValueRef v = AXValueCreate(type, value);
    AXError error = AXUIElementSetAttributeValue(window, name, v);
    CFRelease(v);
    return error;
}

static NSString *move_window(AXUIElementRef window, uint64_t layout) {
    AXUIElementSetMessagingTimeout(window, 0.25);
    CFTypeRef full = NULL;
    AXUIElementCopyAttributeValue(window, CFSTR("AXFullScreen"), &full);
    bool fullscreen = full && CFGetTypeID(full) == CFBooleanGetTypeID() && CFBooleanGetValue(full);
    if (full) CFRelease(full);
    if (fullscreen) return @"Exit full screen before moving this window";
    CGRect frame;
    if (!ax_rect(window, &frame)) return @"Cannot read window position";
    CGFloat top = NSScreen.screens.firstObject.frame.size.height;
    CGRect area = CGRectZero;
    CGFloat best = -1;
    for (NSScreen *screen in NSScreen.screens) {
        NSRect v = screen.visibleFrame;
        CGRect r = CGRectMake(v.origin.x, top - v.origin.y - v.size.height, v.size.width, v.size.height);
        CGRect both = CGRectIntersection(frame, r);
        CGFloat overlap = CGRectIsNull(both) ? 0 : both.size.width * both.size.height;
        if (overlap >= best) {
            best = overlap;
            area = r;
        }
    }
    CGFloat split = floor(area.size.width / 2);
    bool resize = layout != 2;
    if (layout == 0) area.size.width = split;
    if (layout == 1) {
        area.origin.x += split;
        area.size.width -= split;
    }
    if (layout == 2) {
        area.origin.x += round((area.size.width - frame.size.width) / 2);
        area.origin.y += round((area.size.height - frame.size.height) / 2);
    }
    Boolean settable = false;
    if (resize && (AXUIElementIsAttributeSettable(window, kAXSizeAttribute, &settable) != kAXErrorSuccess || !settable)) return @"This window cannot be resized";
    if (resize && ax_set(window, kAXSizeAttribute, kAXValueCGSizeType, &area.size) != kAXErrorSuccess) return @"Could not resize this window";
    if (ax_set(window, kAXPositionAttribute, kAXValueCGPointType, &area.origin) != kAXErrorSuccess) return @"Could not move this window";
    if (resize && ax_set(window, kAXSizeAttribute, kAXValueCGSizeType, &area.size) != kAXErrorSuccess) return @"Could not resize this window";
    return @"";
}

uint64_t bl_move_window(uint64_t layout) {
    @autoreleasepool {
        if (!trusted()) return bl_return(@"Allow Blood Launcher in Privacy & Security > Accessibility");
        if (g_target_pid <= 0) return bl_return(@"No active application");
        AXUIElementRef app = AXUIElementCreateApplication(g_target_pid);
        AXUIElementSetMessagingTimeout(app, 0.25);
        CFTypeRef window = NULL;
        AXError error = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &window);
        CFRelease(app);
        if (error != kAXErrorSuccess || !window) return bl_return(@"No focused window");
        NSString *message = move_window(window, layout);
        CFRelease(window);
        return bl_return(message);
    }
}

static unsigned g_cursor_turn;

static void move_cursor(NSString *app, NSPoint start, CFTimeInterval deadline, unsigned turn) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSPoint mouse = NSEvent.mouseLocation;
        if (turn != g_cursor_turn || CACurrentMediaTime() >= deadline || hypot(mouse.x - start.x, mouse.y - start.y) > 2) return;
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        NSString *path = front.bundleURL.path;
        if ([path isEqualToString:app] || [path.stringByResolvingSymlinksInPath isEqualToString:app]) {
            NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
            for (NSDictionary *info in windows) {
                CGRect bounds;
                if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(id)kCGWindowBounds], &bounds)) continue;
                if ([info[(id)kCGWindowLayer] intValue] != 0 || [info[(id)kCGWindowAlpha] doubleValue] <= 0 || bounds.size.width <= 50 || bounds.size.height <= 50) continue;
                if ([info[(id)kCGWindowOwnerPID] intValue] == front.processIdentifier) {
                    CGWarpMouseCursorPosition(CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds)));
                    CGAssociateMouseAndMouseCursorPosition(true);
                    return;
                }
                break;
            }
        }
        move_cursor(app, start, deadline, turn);
    });
}

uint64_t bl_cancel_cursor(void) {
    return ++g_cursor_turn;
}

uint64_t bl_open_app(const uint8_t *bytes, uint64_t len, uint64_t follow) {
    @autoreleasepool {
        NSString *path = bl_string(bytes, len);
        NSURL *url = [NSURL fileURLWithPath:path];
        bool done = false;
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if ([app.bundleURL.path isEqualToString:path]) {
                done = [app activateWithOptions:0];
                break;
            }
        }
        if (!done && ![NSWorkspace.sharedWorkspace openURL:url]) {
            return bl_return([NSString stringWithFormat:@"Could not open %@", path.lastPathComponent.stringByDeletingPathExtension]);
        }
        if (follow) move_cursor(path.stringByResolvingSymlinksInPath, NSEvent.mouseLocation, CACurrentMediaTime() + 2, ++g_cursor_turn);
        return bl_return(@"");
    }
}

static NSString *run(NSString *tool, NSArray<NSString *> *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardError = pipe;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return error.localizedDescription;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus == 0) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

uint64_t bl_calm(void) {
    return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

static uint64_t g_clock;

uint64_t bl_now(void) {
    return g_clock ? g_clock : clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

uint64_t bl_set_clock(uint64_t now) {
    g_clock = now;
    return 1;
}

uint64_t bl_sleep(void) {
    @autoreleasepool {
        return bl_return(run(@"/usr/bin/pmset", @[ @"sleepnow" ]) ? @"Could not put this Mac to sleep" : @"");
    }
}

uint64_t bl_toggle_appearance(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *script = [NSString stringWithContentsOfFile:bl_resource(@"ToggleAppearance.applescript") encoding:NSUTF8StringEncoding error:nil];
            NSString *failure = run(@"/usr/bin/osascript", @[ @"-e", script ?: @"" ]);
            NSString *message = @"";
            if (failure) {
                NSLog(@"System Events: %@", failure);
                message = [failure containsString:@"-1743"] ? @"Allow Blood Launcher in Privacy & Security > Automation" : @"System Events could not switch appearance";
            }
            bl_emit(@[ @"appearance", message ]);
        }
    });
    return 1;
}

uint64_t bl_relaunch(void) {
    @autoreleasepool {
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        task.arguments = @[ @"-c", @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open -g \"$2\"", @"sh",
                            [NSString stringWithFormat:@"%d", getpid()], NSBundle.mainBundle.bundlePath ];
        return [task launchAndReturnError:nil];
    }
}

uint64_t bl_input_target(void) {
    @autoreleasepool {
        if (g_target_pid <= 0 || g_target_pid == getpid()) return bl_return(@"No active app. Use Command + Return to copy.");
        if (!trusted()) return bl_return(@"Allow Blood Launcher in Accessibility or press ⌘↩ to copy");
        return bl_return(@"");
    }
}

uint64_t bl_insert(const uint8_t *bytes, uint64_t len, int64_t change_count) {
    @autoreleasepool {
        NSString *text = bl_string(bytes, len);
        bool paste = text.length == 0;
        if (paste && NSPasteboard.generalPasteboard.changeCount != change_count) return 0;
        if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != g_target_pid) return 0;
        CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
        for (int down = 1; down >= 0; down--) {
            CGEventRef event = CGEventCreateKeyboardEvent(source, paste ? 9 : 0, down);
            if (paste) {
                CGEventSetFlags(event, kCGEventFlagMaskCommand);
            } else {
                UniChar chars[64];
                NSUInteger n = MIN(text.length, 64);
                [text getCharacters:chars range:NSMakeRange(0, n)];
                CGEventKeyboardSetUnicodeString(event, n, chars);
            }
            CGEventPostToPid(g_target_pid, event);
            CFRelease(event);
        }
        CFRelease(source);
        return 1;
    }
}

#define MAX_IMAGE (32 * 1024 * 1024)
#define MAX_TEXT (1024 * 1024)
#define MAX_FORMAT (4 * 1024 * 1024)

static NSString *const FILE_URL = @"public.file-url";
static dispatch_source_t g_poll;
static dispatch_queue_t g_clip_queue;
static _Atomic int64_t g_ignore = -1;
static _Atomic uint64_t g_generation;
static _Atomic bool g_paused;

static bool private_name(NSString *name) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[ @"concealedtype", @"transienttype", @"transientpasteboardtype", @"autogeneratedtype", @"pasteboard generator type",
                  @"password", @"agilebits", @"bitwarden", @"dashlane", @"keepass", @"keeweb", @"strongbox", @"lastpass", @"protonpass",
                  @"proton pass", @"proton.pass", @"nordpass", @"keepersecurity", @"enpass", @"keychainaccess",
                  @"com.apple.isremote-clipboard", @"org.nspasteboard.exclude" ];
    });
    NSString *lower = name.lowercaseString;
    for (NSString *key in keys) {
        if ([lower containsString:key]) return true;
    }
    return false;
}

static bool private_types(NSArray<NSString *> *types) {
    for (NSString *type in types) {
        if (private_name(type)) return true;
    }
    return false;
}

static bool save(NSString *dir, NSString *name, NSData *data) {
    return [data writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES];
}

static CGContextRef canvas(size_t w, size_t h) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    return ctx;
}

static CGImageRef finish(CGContextRef ctx) {
    CGImageRef image = ctx ? CGBitmapContextCreateImage(ctx) : NULL;
    if (ctx) CGContextRelease(ctx);
    return image;
}

static CGImageRef render_pdf(NSURL *url, size_t pixels) {
    CGPDFDocumentRef document = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
    CGPDFPageRef page = document ? CGPDFDocumentGetPage(document, 1) : NULL;
    CGImageRef image = NULL;
    if (page) {
        CGRect box = CGPDFPageGetBoxRect(page, kCGPDFCropBox);
        bool turned = CGPDFPageGetRotationAngle(page) % 180 != 0;
        CGFloat pw = turned ? box.size.height : box.size.width, ph = turned ? box.size.width : box.size.height;
        size_t w = pixels, h = (size_t)MIN(MAX(1, round(pixels * ph / MAX(pw, 1))), 8192);
        CGContextRef ctx = canvas(w, h);
        if (ctx) {
            CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
            CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
            CGContextScaleCTM(ctx, w / pw, h / ph);
            CGContextConcatCTM(ctx, CGPDFPageGetDrawingTransform(page, kCGPDFCropBox, CGRectMake(0, 0, pw, ph), 0, true));
            CGContextDrawPDFPage(ctx, page);
        }
        image = finish(ctx);
    }
    if (document) CGPDFDocumentRelease(document);
    return image;
}

static CGImageRef render_image(NSURL *url, size_t pixels) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return NULL;
    NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize: @(pixels) };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    return image;
}

static CGImageRef render_drawing(NSImage *drawing, size_t pixels) {
    size_t big = MAX(pixels, 256);
    CGContextRef ctx = canvas(big, big);
    if (!drawing || !ctx) return NULL;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    [drawing drawInRect:NSMakeRect(0, 0, big, big) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef image = finish(ctx);
    if (big == pixels || !image) return image;
    CGContextRef small = canvas(pixels, pixels);
    CGContextSetInterpolationQuality(small, kCGInterpolationHigh);
    CGContextDrawImage(small, CGRectMake(0, 0, pixels, pixels), image);
    CGImageRelease(image);
    return finish(small);
}

static CGImageRef render_svg(NSURL *url, size_t pixels) {
    NSImage *drawing = [[NSImage alloc] initWithContentsOfURL:url];
    CGContextRef ctx = canvas(pixels, pixels);
    if (!drawing || !ctx) return NULL;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    [drawing drawInRect:NSMakeRect(0, 0, pixels, pixels)];
    [NSGraphicsContext restoreGraphicsState];
    return finish(ctx);
}

static CGImageRef render_glyph(NSString *text, size_t pixels) {
    CGContextRef ctx = canvas(pixels, pixels);
    if (!ctx) return NULL;
    CTFontRef font = CTFontCreateWithName(CFSTR("AppleColorEmoji"), pixels, NULL);
    NSAttributedString *string = [[NSAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)font }];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
    CGFloat ascent, descent, width = CTLineGetTypographicBounds(line, &ascent, &descent, NULL);
    CGContextSetTextPosition(ctx, (pixels - width) / 2, (pixels - ascent + descent) / 2);
    CTLineDraw(line, ctx);
    CFRelease(line);
    CFRelease(font);
    return finish(ctx);
}

static CGImageRef render_symbol(NSString *value, size_t pixels) {
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@":"];
    unsigned ink = 0;
    [[NSScanner scannerWithString:parts[0]] scanHexInt:&ink];
    NSColor *color = [NSColor colorWithSRGBRed:(ink >> 16) / 255.0 green:(ink >> 8 & 255) / 255.0 blue:(ink & 255) / 255.0 alpha:1];
    NSImageSymbolConfiguration *look = [NSImageSymbolConfiguration configurationWithPointSize:pixels weight:NSFontWeightRegular];
    look = [look configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ color ]]];
    NSImage *symbol = [[NSImage imageWithSystemSymbolName:parts.lastObject accessibilityDescription:nil] imageWithSymbolConfiguration:look];
    CGContextRef ctx = canvas(pixels, pixels);
    if (!symbol || !ctx) return NULL;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    double grow = pixels / MAX(symbol.size.width, symbol.size.height), w = symbol.size.width * grow, h = symbol.size.height * grow;
    [symbol drawInRect:NSMakeRect((pixels - w) / 2, (pixels - h) / 2, w, h)];
    [NSGraphicsContext restoreGraphicsState];
    return finish(ctx);
}

CGImageRef bl_picture(NSString *spec) {
    NSArray<NSString *> *parts = [spec componentsSeparatedByString:@":"];
    if (parts.count < 3) return NULL;
    NSString *kind = parts[0], *value = [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@":"];
    size_t pixels = (size_t)parts[1].integerValue;
    if ([kind isEqualToString:@"glyph"]) return render_glyph(value, pixels);
    if ([kind isEqualToString:@"svg"]) return render_svg([NSURL fileURLWithPath:bl_resource(value)], pixels);
    if ([kind isEqualToString:@"symbol"]) return render_symbol(value, pixels);
    if ([kind isEqualToString:@"icon"]) return render_drawing([NSWorkspace.sharedWorkspace iconForFile:value.stringByResolvingSymlinksInPath], pixels);
    NSURL *url = [NSURL fileURLWithPath:value];
    return [value.pathExtension.lowercaseString isEqualToString:@"pdf"] ? render_pdf(url, pixels) : render_image(url, pixels);
}

static NSArray<NSString *> *capture_image(NSString *dir, NSString *type, NSData *data) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSInteger w = [info[(id)kCGImagePropertyPixelWidth] integerValue], h = [info[(id)kCGImagePropertyPixelHeight] integerValue];
    NSArray *fields = nil;
    if (w > 0 && h > 0 && w <= 16384 && h <= 16384) {
        NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(MIN(MAX(w, h), 1024)) };
        CGImageRef small = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        if (small) {
            NSMutableData *png = [NSMutableData new];
            CGImageDestinationRef out = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
            CGImageDestinationAddImage(out, small, NULL);
            bool ok = CGImageDestinationFinalize(out);
            CFRelease(out);
            CGImageRelease(small);
            if (ok && save(dir, @"preview.png", png) && save(dir, type, data)) {
                fields = @[ @"image", type, [NSString stringWithFormat:@"%ld", (long)w], [NSString stringWithFormat:@"%ld", (long)h],
                            [NSString stringWithFormat:@"%lu", (unsigned long)data.length] ];
            }
        }
    }
    CFRelease(source);
    return fields;
}

static NSArray<NSString *> *capture_payload(NSString *dir, NSArray<NSPasteboardItem *> *items) {
    if (items.count == 0 || items.count > 1024) return nil;
    bool files = false;
    for (NSPasteboardItem *item in items) {
        if (private_types(item.types)) return nil;
        files |= [item.types containsObject:FILE_URL];
    }
    if (files) {
        NSMutableArray *fields = [NSMutableArray arrayWithObject:@"files"];
        for (NSPasteboardItem *item in items) {
            NSURL *url = [NSURL URLWithString:[item stringForType:FILE_URL] ?: @""];
            NSString *path = url.fileURL ? url.filePathURL.path : nil;
            if (!path.absolutePath || [path containsString:SEPARATOR]) return nil;
            [fields addObject:path];
        }
        return fields;
    }
    if (items.count != 1) return nil;
    NSPasteboardItem *item = items.firstObject;
    for (NSString *type in @[ @"public.png", @"public.jpeg", @"public.tiff" ]) {
        NSData *data = [item.types containsObject:type] ? [item dataForType:type] : nil;
        if (data.length > 0 && data.length <= MAX_IMAGE) return capture_image(dir, type, data);
    }
    NSString *text = [item stringForType:@"public.utf8-plain-text"];
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > MAX_TEXT) text = nil;
    if (!text) text = [item stringForType:@"public.url"];
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (bytes.length > MAX_TEXT || [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) return nil;
    if (!save(dir, @"text.txt", bytes)) return nil;
    for (NSString *type in @[ @"public.url", @"public.rtf", @"public.html", @"com.apple.flat-rtfd" ]) {
        NSData *data = [item.types containsObject:type] ? [item dataForType:type] : nil;
        if (data.length > 0 && data.length <= MAX_FORMAT && !save(dir, type, data)) return nil;
    }
    return @[ @"text" ];
}

static void capture(NSString *root, int64_t count, uint64_t generation) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!app.localizedName || private_name(app.localizedName) || (app.bundleIdentifier && private_name(app.bundleIdentifier))) return;
    if (private_types(board.types)) return;
    NSString *source = [board stringForType:@"org.nspasteboard.source"];
    if (source && private_name(source)) return;
    NSString *dir = [root stringByAppendingPathComponent:[@".pulse-capture-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (mkdir(dir.fileSystemRepresentation, 0700) != 0) return;
    NSArray *payload = capture_payload(dir, board.pasteboardItems);
    if (!payload || board.changeCount != count) {
        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        return;
    }
    NSArray *head = @[ @"clip", [NSString stringWithFormat:@"%llu", generation], dir, app.localizedName, app.bundleURL.path ?: @"" ];
    bl_emit([head arrayByAddingObjectsFromArray:payload]);
}

uint64_t bl_clips_state(uint64_t generation, uint64_t paused) {
    g_generation = generation;
    g_paused = paused != 0;
    return 1;
}

uint64_t bl_clips_ignore(void) {
    g_ignore = NSPasteboard.generalPasteboard.changeCount;
    return 1;
}

uint64_t bl_clips_watch(const uint8_t *bytes, uint64_t len) {
    @autoreleasepool {
        if (g_poll) return 1;
        NSString *root = bl_string(bytes, len);
        g_clip_queue = dispatch_queue_create("clipboard", DISPATCH_QUEUE_SERIAL);
        __block int64_t seen = NSPasteboard.generalPasteboard.changeCount;
        g_poll = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_clip_queue);
        dispatch_source_set_timer(g_poll, DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(g_poll, ^{
            @autoreleasepool {
                int64_t count = NSPasteboard.generalPasteboard.changeCount;
                if (count == seen) return;
                seen = count;
                if (!g_paused && g_ignore != count) capture(root, count, g_generation);
            }
        });
        dispatch_resume(g_poll);
        return 1;
    }
}

uint64_t bl_recognize(const uint8_t *id_bytes, uint64_t id_len, const uint8_t *path_bytes, uint64_t path_len) {
    NSString *id = bl_string(id_bytes, id_len), *path = bl_string(path_bytes, path_len);
    static dispatch_queue_t queue;
    if (!queue) queue = dispatch_queue_create("ocr", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    dispatch_async(queue, ^{
        @autoreleasepool {
            VNRecognizeTextRequest *request = [VNRecognizeTextRequest new];
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithURL:[NSURL fileURLWithPath:path] options:@{}];
            if (![handler performRequests:@[ request ] error:nil]) return;
            NSMutableArray *lines = [NSMutableArray new];
            for (VNRecognizedTextObservation *line in request.results) {
                NSString *text = [line topCandidates:1].firstObject.string;
                if (text) [lines addObject:text];
            }
            if (lines.count) bl_emit(@[ @"ocr", id, [lines componentsJoinedByString:@"\n"] ]);
        }
    });
    return 1;
}

static NSMutableArray<id<NSPasteboardWriting>> *g_board;

uint64_t bl_board_begin(void) {
    g_board = [NSMutableArray new];
    return 1;
}

static NSPasteboardItem *board_item(void) {
    if (g_board.count == 0) [g_board addObject:[NSPasteboardItem new]];
    return (NSPasteboardItem *)g_board.firstObject;
}

uint64_t bl_board_text(const uint8_t *bytes, uint64_t len) {
    @autoreleasepool { return [board_item() setString:bl_string(bytes, len) forType:@"public.utf8-plain-text"]; }
}

uint64_t bl_board_data(const uint8_t *type, uint64_t type_len, const uint8_t *path, uint64_t path_len) {
    @autoreleasepool {
        NSData *data = [NSData dataWithContentsOfFile:bl_string(path, path_len)];
        return data && [board_item() setData:data forType:bl_string(type, type_len)];
    }
}

uint64_t bl_board_file(const uint8_t *path, uint64_t len) {
    @autoreleasepool {
        [g_board addObject:[NSURL fileURLWithPath:bl_string(path, len)]];
        return 1;
    }
}

int64_t bl_board_commit(void) {
    @autoreleasepool {
        if (g_board.count == 0) return -1;
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        [board clearContents];
        bool ok = [board writeObjects:g_board];
        g_board = nil;
        g_ignore = board.changeCount;
        return ok ? board.changeCount : -1;
    }
}

uint64_t bl_clone(const uint8_t *from, uint64_t from_len, const uint8_t *to, uint64_t to_len) {
    @autoreleasepool {
        return clonefile(bl_string(from, from_len).fileSystemRepresentation, bl_string(to, to_len).fileSystemRepresentation, 0) == 0;
    }
}

static CTFontRef font_at(NSString *path, double size) {
    static NSMutableDictionary<NSString *, id> *fonts;
    if (!fonts) fonts = [NSMutableDictionary new];
    NSString *key = [NSString stringWithFormat:@"%@ %g", path, size];
    id font = fonts[key];
    if (!font) {
        NSArray *found = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)[NSURL fileURLWithPath:path]));
        CTFontRef made = found.count ? CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)found.firstObject, size, NULL) : CTFontCreateWithName(CFSTR("Helvetica"), size, NULL);
        fonts[key] = font = CFBridgingRelease(made);
    }
    return (__bridge CTFontRef)font;
}

static double text_width(NSString *text, CTFontRef font) {
    NSAttributedString *attributed = [[NSAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)font }];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attributed);
    double width = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    CFRelease(line);
    return width;
}

uint64_t bl_fit(const uint8_t *bytes, uint64_t len, const uint8_t *font_path, uint64_t font_len, double size, double width, uint64_t middle) {
    @autoreleasepool {
        NSString *text = [[bl_string(bytes, len) componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
        CTFontRef font = font_at(bl_string(font_path, font_len), size);
        if (text.length > 1000) text = [text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:1000].location];
        if (text_width(text, font) <= width) return bl_return(text);
        NSUInteger low = 0, high = text.length;
        NSString *best = @"…";
        while (low < high) {
            NSUInteger keep = (low + high + 1) / 2, head = middle ? (keep + 1) / 2 : keep, tail = keep - head;
            NSString *start = [text substringToIndex:[text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, head)].length];
            NSString *end = tail ? [text substringFromIndex:[text rangeOfComposedCharacterSequenceAtIndex:text.length - tail].location] : @"";
            NSString *whole = [NSString stringWithFormat:@"%@…%@", start, end];
            if (text_width(whole, font) <= width) {
                best = whole;
                low = keep;
            } else {
                high = keep - 1;
            }
        }
        return bl_return(best);
    }
}

uint64_t bl_wrap(const uint8_t *bytes, uint64_t len, const uint8_t *font_path, uint64_t font_len, double size, double width, uint32_t *out, uint64_t cap) {
    @autoreleasepool {
        NSString *text = bl_string(bytes, len);
        CTFontRef font = font_at(bl_string(font_path, font_len), size);
        NSAttributedString *attributed = [[NSAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)font }];
        CTTypesetterRef typesetter = CTTypesetterCreateWithAttributedString((__bridge CFAttributedStringRef)attributed);
        CFIndex at = 0, total = (CFIndex)text.length;
        uint64_t lines = 0, offset = 0;
        while (at < total && lines < cap) {
            CFIndex count = CTTypesetterSuggestLineBreak(typesetter, at, width);
            if (count <= 0) break;
            offset += [[text substringWithRange:NSMakeRange(at, count)] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            out[lines++] = (uint32_t)offset;
            at += count;
        }
        CFRelease(typesetter);
        return lines;
    }
}
