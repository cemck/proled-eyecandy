#import <AppKit/AppKit.h>
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>

extern int DisplayServicesGetBrightness(CGDirectDisplayID, float *);
extern int DisplayServicesSetBrightness(CGDirectDisplayID, float);
extern int CoreDisplay_Display_GetActivePresetIndex(CGDirectDisplayID);
extern int CoreDisplay_Display_SetActivePresetIndex(CGDirectDisplayID, int);
extern int CoreDisplay_Display_GetPresetCount(CGDirectDisplayID);
extern CFDictionaryRef CoreDisplay_Display_CopyPreset(CGDirectDisplayID, int) CF_RETURNS_RETAINED;
extern void SLSSetAccessibilityAdjustments(CFDictionaryRef);

static NSScreen *panel(void) {
    for (NSScreen *s in NSScreen.screens)
        if (CGDisplayIsBuiltin([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue])) return s;
    return nil;
}

enum { kGamutP3AdobeRGB = 200 }; // GamutStrength value. Other values are a percentage of the sRGB-to-P3 stretch.

static BOOL adobePresetActive(void) {
    NSNumber *display = panel().deviceDescription[@"NSScreenNumber"];
    if (!display) return NO;
    unsigned d = display.unsignedIntValue;
    NSDictionary *p = CFBridgingRelease(CoreDisplay_Display_CopyPreset(d, CoreDisplay_Display_GetActivePresetIndex(d)));
    return [p[@"PresetColorSpace"] intValue] == 6; // P3 + Adobe RGB
}

// Stretches sRGB onto wider primaries in the display pipeline (no window, no resampling).
// WindowServer reads the matrix in linear sRGB, so each one is inverse(sRGB) * target primaries. strength 0 is identity and 1 is the full stretch. Every row sums to 1, so grays stay neutral.
static void setGamut(float strength, BOOL adobe) {
    NSNumber *display = panel().deviceDescription[@"NSScreenNumber"];
    if (!display) return;
    static const float toP3[9] = {1.2249,-0.2247,-0.0002, -0.0420,1.0419,0.0001, -0.0197,-0.0786,1.0983};
    // P3 red and blue with Adobe RGB green.
    static const float toP3Adobe[9] = {1.4179,-0.4179,0, -0.0486,1.0486,0, -0.0227,-0.0450,1.0677};
    const float *full = adobe ? toP3Adobe : toP3;
    float m[9];
    for (int i = 0; i < 9; i++) { float one = i % 4 == 0; m[i] = one + strength * (full[i] - one); }
    NSString *key = @"com.apple.SkyLight.kSLSAccessibilityAdjustment";
    NSMutableDictionary *d = [@{[key stringByAppendingString:@"TargetDisplay"]: display} mutableCopy];
    if (strength > 0) { // Without a matrix, WindowServer resets the display to identity.
        d[[key stringByAppendingString:@"Matrix"]] = [NSData dataWithBytes:m length:sizeof m];
        d[[key stringByAppendingString:@"Scale"]] = @1.0;
    }
    SLSSetAccessibilityAdjustments((__bridge CFDictionaryRef)d);
}

static int presetNamed(CGDirectDisplayID display, NSString *name) {
    for (int i = 0; i < CoreDisplay_Display_GetPresetCount(display); i++) {
        NSDictionary *p = CFBridgingRelease(CoreDisplay_Display_CopyPreset(display, i));
        if ([p[@"PresetValid"] boolValue] && [p[@"PresetName"] isEqual:name]) return i;
    }
    return -1;
}

// Set while color-accurate mode is on: the preset it uses, plus what to go back to. Survives a crash or restart.
static NSString *const kAccurate = @"AccurateMode";
static NSDictionary *accurateMode(void) { return [NSUserDefaults.standardUserDefaults dictionaryForKey:kAccurate]; }

// A LaunchAgent, because SMAppService refuses the ad hoc signature of local builds.
static NSString *const kAgentLabel = @"local.proled.brightness.login";
static NSURL *agentURL(void) {
    return [NSFileManager.defaultManager.homeDirectoryForCurrentUser URLByAppendingPathComponent:
            [NSString stringWithFormat:@"Library/LaunchAgents/%@.plist", kAgentLabel]];
}
static BOOL opensAtLogin(void) { return [agentURL() checkResourceIsReachableAndReturnError:nil]; }
static BOOL writeAgent(NSError **error) {
    NSURL *url = agentURL();
    NSDictionary *agent = @{@"Label": kAgentLabel, @"ProgramArguments": @[NSBundle.mainBundle.executablePath],
                            @"RunAtLoad": @YES, @"LimitLoadToSessionType": @"Aqua", @"ProcessType": @"Interactive",
                            @"AssociatedBundleIdentifiers": @"local.proled.brightness"};
    return [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]
        && [agent writeToURL:url error:error];
}

@interface BrightnessMenu : NSObject <NSApplicationDelegate, MTKViewDelegate, NSMenuDelegate>
@end

@implementation BrightnessMenu {
    NSStatusItem *_item;
    NSMenuItem *_toggle, *_info, *_login, *_accurate, *_leave;
    NSArray<NSMenuItem *> *_gamut;
    NSWindow *_window;
    MTKView *_surface;
    id<MTLCommandQueue> _queue;
    CGDirectDisplayID _display;
    float _previous, _targetGain;
    int _preset;
    NSTimer *_timer;
    NSDate *_started;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (opensAtLogin()) writeAgent(nil); // Follows the app if it was moved.
    [self restoreBrightness:NO];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    menu.delegate = self;
    _toggle = [menu addItemWithTitle:@"Use 1,000-nit mode" action:@selector(toggle:) keyEquivalent:@""];
    _toggle.target = self;
    _info = [menu addItemWithTitle:@"Normal brightness" action:nil keyEquivalent:@""];
    _info.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    NSMutableArray *gamut = [NSMutableArray new];
    for (NSArray *level in @[@[@"Standard colors", @0], @[@"Full gamut colors (P3)", @100], @[@"Full gamut colors (P3 + Adobe RGB)", @(kGamutP3AdobeRGB)], @[@"Extra vivid colors", @160]]) {
        NSMenuItem *choice = [menu addItemWithTitle:level[0] action:@selector(chooseGamut:) keyEquivalent:@""];
        choice.target = self; choice.tag = [level[1] integerValue];
        [gamut addObject:choice];
    }
    _gamut = gamut;
    [menu addItem:NSMenuItem.separatorItem];
    _accurate = [menu addItemWithTitle:@"Color-accurate mode" action:nil keyEquivalent:@""];
    _accurate.submenu = [NSMenu new];
    _accurate.submenu.autoenablesItems = NO;
    for (NSArray *use in @[@[@"Photo and wide gamut (P3, 160 nits)", @"Photography (P3-D65)"],
                           @[@"Photo (Adobe RGB, 160 nits)", @"Photography (Adobe RGB-D65)"],
                           @[@"Web (sRGB, 80 nits)", @"Internet & Web (sRGB)"]]) {
        NSMenuItem *choice = [_accurate.submenu addItemWithTitle:use[0] action:@selector(enterAccurate:) keyEquivalent:@""];
        choice.target = self; choice.representedObject = use[1];
    }
    _leave = [menu addItemWithTitle:@"Return to vivid settings" action:@selector(leaveAccurate:) keyEquivalent:@""];
    _leave.target = self;
    [menu addItem:NSMenuItem.separatorItem];
    _login = [menu addItemWithTitle:@"Open at login" action:@selector(toggleLogin:) keyEquivalent:@""];
    _login.target = self;
    [menu addItemWithTitle:@"Quit PROLED Eyecandy" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
    _item.menu = menu;
    if (accurateMode()) _info.title = @"Color-accurate mode";
    [self updateIcon];
    [self applyGamut];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applyGamut) name:NSApplicationDidChangeScreenParametersNotification object:nil];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(wake:) name:NSWorkspaceScreensDidWakeNotification object:nil];
    [workspace addObserver:self selector:@selector(applyGamut) name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];
    for (NSString *name in @[NSWorkspaceScreensDidSleepNotification, NSWorkspaceWillSleepNotification, NSWorkspaceSessionDidResignActiveNotification])
        [workspace addObserver:self selector:@selector(suspend:) name:name object:nil];
}
- (void)updateIcon {
    NSString *symbol = accurateMode() ? @"checkmark.seal" : _window ? @"sun.max.fill" : @"sun.max";
    _item.button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"PROLED Eyecandy"];
    _item.button.image.template = YES;
    _item.button.toolTip = [@"PROLED Eyecandy — " stringByAppendingString:_info.title];
    _toggle.title = _window ? @"Return to normal brightness" : @"Use 1,000-nit mode";
}
- (void)menuWillOpen:(NSMenu *)menu {
    NSDictionary *accurate = accurateMode();
    _toggle.enabled = !accurate && (_window || panel());
    _accurate.enabled = panel() != nil;
    _accurate.state = accurate != nil;
    _leave.hidden = !accurate;
    for (NSMenuItem *choice in _accurate.submenu.itemArray) choice.state = [choice.representedObject isEqual:accurate[@"name"]];
    BOOL adobe = adobePresetActive();
    for (NSMenuItem *choice in _gamut) {
        choice.enabled = !accurate;
        if (choice.tag != kGamutP3AdobeRGB) continue;
        choice.enabled = !accurate && adobe;
        choice.toolTip = adobe || accurate ? nil : @"Select the Apple XDR Display (P3 + Adobe RGB) preset in Displays first.";
    }
    [self applyGamut];
    _login.state = opensAtLogin();
}
- (void)chooseGamut:(NSMenuItem *)choice {
    [NSUserDefaults.standardUserDefaults setInteger:choice.tag forKey:@"GamutStrength"];
    if (choice.tag == 0) setGamut(0, NO);
    [self applyGamut];
}
- (void)applyGamut {
    NSInteger strength = [NSUserDefaults.standardUserDefaults integerForKey:@"GamutStrength"];
    BOOL accurate = accurateMode() != nil;
    for (NSMenuItem *choice in _gamut) choice.state = !accurate && choice.tag == strength;
    if (accurate) { if (strength > 0) setGamut(0, NO); return; }
    if (strength == kGamutP3AdobeRGB) setGamut(1, adobePresetActive()); // Plain P3 on other presets.
    else if (strength > 0) setGamut(strength / 100.0, NO); // Standard sends nothing, so it never clears an Accessibility filter.
}
- (void)enterAccurate:(NSMenuItem *)choice {
    CGDirectDisplayID display = [panel().deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    int target = display ? presetNamed(display, choice.representedObject) : -1;
    if (target < 0) { [self fail:@"That display preset is unavailable."]; return; }
    NSDictionary *old = accurateMode();
    BOOL boost = old ? [old[@"boost"] boolValue] : _window != nil;
    int before = CoreDisplay_Display_GetActivePresetIndex(display);
    int home = old ? [old[@"home"] intValue] : before;
    if (_window) [self stop];
    [NSUserDefaults.standardUserDefaults setObject:@{@"name": choice.representedObject, @"preset": @(target), @"home": @(home), @"boost": @(boost)} forKey:kAccurate];
    [self applyGamut];
    CoreDisplay_Display_SetActivePresetIndex(display, target);
    _info.title = @"Color-accurate mode";
    [self updateIcon];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!accurateMode() || [accurateMode()[@"preset"] intValue] != target) return;
        // Only an unchanged preset is a refusal. Any other one was picked by the user, so colors stay accurate.
        if (before == target || CoreDisplay_Display_GetActivePresetIndex(display) != before) return;
        [self leaveAccurate:nil];
        [self fail:@"macOS declined the display preset, so color-accurate mode is off."];
    });
}
- (void)restoreHomePreset {
    NSDictionary *saved = accurateMode();
    CGDirectDisplayID display = [panel().deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    // Keep a preset the user picked in System Settings meanwhile.
    if (display && CoreDisplay_Display_GetActivePresetIndex(display) == [saved[@"preset"] intValue])
        CoreDisplay_Display_SetActivePresetIndex(display, [saved[@"home"] intValue]);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kAccurate];
}
- (void)leaveAccurate:(id)sender {
    BOOL boost = [accurateMode()[@"boost"] boolValue];
    [self restoreHomePreset];
    _info.title = @"Normal brightness";
    [self applyGamut];
    [self updateIcon];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ // The preset needs a moment to settle.
        if (accurateMode()) return;
        [self applyGamut];
        if (boost && !self->_window) [self toggle:nil];
    });
}
- (void)toggleLogin:(id)sender {
    NSError *error;
    if (opensAtLogin() ? ![NSFileManager.defaultManager removeItemAtURL:agentURL() error:&error] : !writeAgent(&error)) {
        NSAlert *alert = [NSAlert new]; alert.messageText = @"Open at login"; alert.informativeText = error.localizedDescription;
        [alert runModal];
    }
}
- (void)toggle:(id)sender {
    if (_window) { [self stop]; return; }
    NSScreen *screen = panel();
    _display = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if (!screen || screen.maximumPotentialExtendedDynamicRangeColorComponentValue <= 1) {
        [self fail:@"XDR is unavailable on the built-in display."]; return;
    }
    _preset = CoreDisplay_Display_GetActivePresetIndex(_display);
    NSDictionary *p = CFBridgingRelease(CoreDisplay_Display_CopyPreset(_display, _preset));
    float sliderMax = [p[@"PresetHostMaxSliderBrightness"] floatValue];
    if (sliderMax <= 0 || sliderMax >= 1000 || [p[@"PresetHostMaxAutoBrightness"] floatValue] < 1000 || [p[@"PresetMaxHDRLuminance"] floatValue] < 1000 ||
        [p[@"PresetHostDisableUserAdjustments"] boolValue] || DisplayServicesGetBrightness(_display, &_previous)) {
        [self fail:@"Select the Apple XDR Display preset in Displays first."]; return;
    }
    id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
    _queue = [gpu newCommandQueue];
    if (!_queue) { [self fail:@"Metal is unavailable."]; return; }
    _targetGain = 1000 / sliderMax;
    NSRect rect = screen.frame;
    _surface = [[MTKView alloc] initWithFrame:NSMakeRect(0,0,rect.size.width,rect.size.height) device:gpu];
    _surface.colorPixelFormat = MTLPixelFormatRGBA16Float;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
    _surface.colorspace = space;
    CGColorSpaceRelease(space);
    CAMetalLayer *metal = (CAMetalLayer *)_surface.layer;
    metal.wantsExtendedDynamicRangeContent = YES;
    metal.opaque = NO;
    metal.compositingFilter = @"multiply";
    // A constant linear-light multiplier. The desktop retains its native backing resolution.
    _surface.autoResizeDrawable = NO;
    _surface.drawableSize = CGSizeMake(1,1);
    _surface.clearColor = MTLClearColorMake(_targetGain,_targetGain,_targetGain,1);
    _surface.preferredFramesPerSecond = 2;
    _surface.delegate = self;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"slider": @(_previous), @"preset": @(_preset)} forKey:@"BrightnessToRestore"];
    if (DisplayServicesSetBrightness(_display, 1)) {
        [defaults removeObjectForKey:@"BrightnessToRestore"];
        [self fail:@"macOS declined the brightness change."]; return;
    }

    _window = [[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.ignoresMouseEvents = YES;
    _window.hasShadow = NO;
    _window.opaque = NO;
    _window.backgroundColor = NSColor.clearColor;
    _window.animationBehavior = NSWindowAnimationBehaviorNone;
    _window.level = NSScreenSaverWindowLevel;
    _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    _window.alphaValue = 0;
    _window.contentView = _surface;
    [_window setFrame:rect display:NO];
    [_window orderFrontRegardless];
    [_surface draw];
    _info.title = @"Preparing XDR…";
    [self updateIcon];
    _started = [NSDate date];
    _timer = [NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)drawInMTKView:(MTKView *)view {
    MTLRenderPassDescriptor *pass = view.currentRenderPassDescriptor;
    id<CAMetalDrawable> drawable = view.currentDrawable;
    if (!pass || !drawable) return;
    id<MTLCommandBuffer> buffer = [_queue commandBuffer];
    [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
    [buffer presentDrawable:drawable];
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_surface != view || !self->_window) return;
            if (finished.status == MTLCommandBufferStatusCompleted) self->_window.alphaValue = 1;
            else { [self stop]; [self fail:@"Metal could not display the brightness layer."]; }
        });
    }];
    [buffer commit];
}
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}
- (void)refresh:(NSTimer *)timer {
    NSScreen *screen = panel();
    if (!screen || [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] != _display ||
        CoreDisplay_Display_GetActivePresetIndex(_display) != _preset) { [self stop]; return; }
    float slider;
    if (DisplayServicesGetBrightness(_display, &slider)) { [self stop]; return; }
    if (-_started.timeIntervalSinceNow > 4 && slider < 0.99) { [self stop]; return; }
    float available = MAX(1,screen.maximumExtendedDynamicRangeColorComponentValue);
    if (!NSEqualRects(screen.frame,_window.frame)) [_window setFrame:screen.frame display:YES];
    NSString *status = available >= _targetGain - 0.01 ? @"1,000-nit target" : @"Limited by available XDR brightness";
    if (![_info.title isEqualToString:status]) {
        _info.title = status;
        [self updateIcon];
    }
}
- (void)stop {
    [_timer invalidate]; _timer = nil;
    [self restoreBrightness:-_started.timeIntervalSinceNow < 4];
    _surface.paused = YES; _surface.delegate = nil;
    [_window orderOut:nil]; [_window close];
    _surface = nil; _queue = nil; _window = nil;
    _info.title = @"Normal brightness";
    [self updateIcon];
}
- (void)restoreBrightness:(BOOL)stillRamping {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *saved = [defaults dictionaryForKey:@"BrightnessToRestore"];
    if (!saved) return;
    NSScreen *screen = panel();
    unsigned display = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    float current;
    if (!screen || DisplayServicesGetBrightness(display,&current)) return;
    if (CoreDisplay_Display_GetActivePresetIndex(display) == [saved[@"preset"] intValue] &&
        (current >= 0.99 || stillRamping)) {
        if (DisplayServicesSetBrightness(display,[saved[@"slider"] floatValue])) return;
    }
    [defaults removeObjectForKey:@"BrightnessToRestore"];
}
- (void)wake:(NSNotification *)note { [self applyGamut]; if (!_window) [self restoreBrightness:NO]; }
- (void)fail:(NSString *)message {
    _info.title = message; [self updateIcon];
    NSAlert *alert = [NSAlert new]; alert.messageText = @"PROLED Eyecandy"; alert.informativeText = message;
    [alert runModal];
}
- (void)suspend:(NSNotification *)note { if (_window) [self stop]; }
- (void)applicationWillTerminate:(NSNotification *)note {
    if (_window) [self stop];
    if (accurateMode()) [self restoreHomePreset];
    if ([NSUserDefaults.standardUserDefaults integerForKey:@"GamutStrength"] > 0) setGamut(0, NO);
}
@end

int main(void) {
    @autoreleasepool {
        NSString *identifier = NSBundle.mainBundle.bundleIdentifier;
        if (identifier) for (NSRunningApplication *other in [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier])
            if (other.processIdentifier != getpid()) return 0; // Already running.
        NSApplication *app = NSApplication.sharedApplication;
        BrightnessMenu *delegate = [BrightnessMenu new];
        app.delegate = delegate;
        [app run];
        (void)delegate;
    }
    return 0;
}
