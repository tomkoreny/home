// Three pages share one feed. The strip stays at the top of the main display;
// the sheet appears under an item or grows out of the notch; the sky is the
// wallpaper behind everything.
//
//   mac-bar serve PAGE_DIR FEED_PROGRAM   the launchd agent
//   mac-bar toggle|show|refresh NAME       what keys and AeroSpace run

#import <Cocoa/Cocoa.h>
#import <IOKit/ps/IOPowerSources.h>
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>
#import <fcntl.h>
#import <unistd.h>

static NSString *const CommandNotification = @"com.tomkoreny.mac-bar.command";
// A click on the item of an open panel dismisses it on mouse down and
// arrives as a toggle after mouse up; that toggle must not open it again.
static const NSTimeInterval DismissingClickSeconds = 0.5;

// The pages measure from the top left. AppKit measures from the bottom left.
static NSRect frameIn(NSRect bounds, NSDictionary *rect) {
  CGFloat width = [rect[@"width"] doubleValue], height = [rect[@"height"] doubleValue];
  return NSMakeRect(NSMinX(bounds) + [rect[@"x"] doubleValue],
                    NSMaxY(bounds) - [rect[@"y"] doubleValue] - height, width, height);
}

@interface BarWebView : WKWebView
@end

@implementation BarWebView
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
@end

@interface BarWindow : NSPanel
@property(nonatomic, readonly) BarWebView *web;
@property(nonatomic, readonly) NSURL *file;
@property(nonatomic, readonly) BOOL ready;
@property(nonatomic) BOOL keyboard;
@end

@implementation BarWindow {
  NSMutableArray<NSString *> *_waiting;
}

- (instancetype)initWithFile:(NSURL *)file
                    delegate:(id<NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate>)delegate {
  if (!(self = [super initWithContentRect:NSMakeRect(0, 0, 400, 200)
                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                  backing:NSBackingStoreBuffered
                                    defer:NO])) return nil;
  self.delegate = delegate;
  self.opaque = NO;
  self.backgroundColor = NSColor.clearColor;
  self.hasShadow = NO; // the sheet draws the shadow of what is moving inside it
  self.hidesOnDeactivate = NO;
  self.animationBehavior = NSWindowAnimationBehaviorNone;
  self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorIgnoresCycle;
  self.contentView.wantsLayer = YES;

  _file = file;
  WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
  // Without it the sky may show its pictures but not give them to WebGL. The
  // pages load nothing but their own files either way (see the navigation
  // policy), and may read only their own directory.
  [configuration.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
  [configuration.userContentController addScriptMessageHandler:delegate name:@"bar"];
  _web = [[BarWebView alloc] initWithFrame:self.contentView.bounds configuration:configuration];
  _web.navigationDelegate = delegate;
  [_web setValue:@NO forKey:@"drawsBackground"];
  _web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [self.contentView addSubview:_web];
  return self;
}

// WebKit does not follow the pointer when the window has no keyboard.
- (void)followPointer {
  self.acceptsMouseMovedEvents = YES;
  NSTrackingAreaOptions options = NSTrackingActiveAlways | NSTrackingInVisibleRect |
                                  NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved;
  [_web addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:options owner:self userInfo:nil]];
}

- (BOOL)canBecomeKeyWindow {
  return _keyboard;
}

// The notch is outside the rectangle AppKit normally keeps a window in.
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)screen {
  return frame;
}

- (void)loadPage {
  _ready = NO;
  [_web loadFileURL:_file allowingReadAccessToURL:_file.URLByDeletingLastPathComponent];
}

- (void)call:(NSString *)script with:(NSDictionary *)arguments {
  if (!_ready) return;
  [_web callAsyncJavaScript:script arguments:arguments inFrame:nil inContentWorld:WKContentWorld.pageWorld
          completionHandler:nil];
}

- (void)receive:(NSString *)line widget:(NSString *)widget {
  if (_ready) {
    [self call:@"bar.receive(line)" with:@{@"line" : line}];
  } else if (!widget) {
    // Notifications and replies, unlike widgets, have no last value to replay.
    if (!_waiting) _waiting = [NSMutableArray new];
    [_waiting addObject:line];
  }
}

- (void)pageReady:(NSDictionary *)screen widgets:(NSDictionary<NSString *, NSString *> *)widgets {
  _ready = YES;
  if (screen) [self call:@"bar.screen(measures)" with:@{@"measures" : screen}];
  for (NSString *name in widgets) [self receive:widgets[name] widget:name];
  for (NSString *line in _waiting) [self receive:line widget:nil];
  _waiting = nil;
  if (self.visible && self.acceptsMouseMovedEvents) [self hover:self.mouseLocationOutsideOfEventStream];
}

- (void)hover:(NSPoint)point {
  if (NSPointInRect(point, self.contentView.bounds)) {
    [self call:@"bar.hover(x, y)" with:@{@"x" : @(point.x), @"y" : @(NSHeight(self.frame) - point.y)}];
  } else {
    [self call:@"bar.hover(null)" with:nil];
  }
}

- (void)mouseEntered:(NSEvent *)event {
  [self hover:event.locationInWindow];
}

- (void)mouseMoved:(NSEvent *)event {
  [self hover:event.locationInWindow];
}

- (void)mouseExited:(NSEvent *)event {
  [self call:@"bar.hover(null)" with:nil];
}
@end

// Draw into a bitmap, not a view, so the file is 64 pixels at either display scale.
static NSString *iconURL(NSString *bundleID) {
  NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
  NSURL *app = [workspace URLForApplicationWithBundleIdentifier:bundleID];
  if (!app) return nil;
  NSImage *image = [workspace iconForFile:app.path];
  NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                  pixelsWide:64 pixelsHigh:64
                                                               bitsPerSample:8 samplesPerPixel:4
                                                                    hasAlpha:YES isPlanar:NO
                                                              colorSpaceName:NSCalibratedRGBColorSpace
                                                                 bytesPerRow:0 bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
  [image drawInRect:NSMakeRect(0, 0, 64, 64) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1];
  [NSGraphicsContext restoreGraphicsState];
  NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  return [@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]];
}

@interface Controller : NSObject <WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate>
- (void)refresh:(NSString *)name;
@end

static void powerChanged(void *context) {
  [(__bridge Controller *)context refresh:@"battery"];
}

@implementation Controller {
  BarWindow *_strip, *_sheet, *_sky;
  NSMutableArray<NSVisualEffectView *> *_glass;
  NSDictionary *_screen, *_placement, *_news;
  dispatch_queue_t _icons;

  NSString *_widget; // the open panel's, nil for a notification
  NSString *_pending; // waiting for the pages, the item's position or the last close
  NSNumber *_right;
  BOOL _closing;
  id _globalClicks, _localClicks;
  NSString *_dismissedWidget;
  NSTimeInterval _dismissedAt;

  NSURL *_feed;
  NSTask *_child;
  dispatch_queue_t _writes;
  NSUInteger _restartDelay;
  NSMutableDictionary<NSString *, NSString *> *_widgets;
  NSMutableSet<NSString *> *_runs;
}

- (instancetype)initWithPages:(NSURL *)pages feed:(NSURL *)feed {
  if (!(self = [super init])) return nil;
  _feed = feed;
  _widgets = [NSMutableDictionary new];
  _runs = [NSMutableSet new];
  _glass = [NSMutableArray new];
  _icons = dispatch_queue_create("mac-bar.icons", DISPATCH_QUEUE_SERIAL);
  _writes = dispatch_queue_create("mac-bar.writes", DISPATCH_QUEUE_SERIAL);
  _strip = [[BarWindow alloc] initWithFile:[pages URLByAppendingPathComponent:@"strip.html"] delegate:self];
  _sheet = [[BarWindow alloc] initWithFile:[pages URLByAppendingPathComponent:@"sheet.html"] delegate:self];
  _sky = [[BarWindow alloc] initWithFile:[pages URLByAppendingPathComponent:@"sky.html"] delegate:self];
  [_strip followPointer];
  [_sheet followPointer];
  // The native menu must still slide in over the strip at the top edge.
  _strip.level = NSMainMenuWindowLevel - 1;
  _strip.collectionBehavior |= NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenNone;
  _sheet.level = NSPopUpMenuWindowLevel;
  _sheet.collectionBehavior |= NSWindowCollectionBehaviorFullScreenAuxiliary;
  // Over the system's wallpaper, which shows until ours is drawn, and under the
  // icons on the desktop.
  _sky.level = CGWindowLevelForKey(kCGDesktopWindowLevelKey) + 1;
  _sky.collectionBehavior |= NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenNone;
  _sky.ignoresMouseEvents = YES;
  [self layout];
  [_sky orderFrontRegardless];
  [_strip orderFrontRegardless];
  [_sky loadPage];
  [_strip loadPage];
  [_sheet loadPage];

  [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(commandReceived:)
                                                       name:CommandNotification object:nil
                                         suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenChanged:)
                                            name:NSApplicationDidChangeScreenParametersNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(powerModeChanged:)
                                            name:NSProcessInfoPowerStateDidChangeNotification object:nil];
  NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
  for (NSString *name in @[NSWorkspaceDidActivateApplicationNotification, NSWorkspaceDidLaunchApplicationNotification,
                           NSWorkspaceDidTerminateApplicationNotification, NSWorkspaceActiveSpaceDidChangeNotification]) {
    [workspace addObserver:self selector:@selector(spacesChanged:) name:name object:nil];
  }
  [workspace addObserver:self selector:@selector(woke:) name:NSWorkspaceDidWakeNotification object:nil];
  CFRunLoopSourceRef power = IOPSNotificationCreateRunLoopSource(powerChanged, (__bridge void *)self);
  if (power) {
    CFRunLoopAddSource(CFRunLoopGetMain(), power, kCFRunLoopCommonModes);
    CFRelease(power);
  }
  [self startFeed];
  return self;
}

#pragma mark Display and glass

- (void)layout {
  NSScreen *screen = NSScreen.screens.firstObject;
  if (!screen) return;
  NSRect frame = screen.frame;
  CGFloat width = NSWidth(frame), inset = screen.safeAreaInsets.top;
  CGFloat notch = inset ? width - NSWidth(screen.auxiliaryTopLeftArea) - NSWidth(screen.auxiliaryTopRightArea) : 0;
  CGFloat height = inset ? inset + 6 : 36;
  _screen = @{@"width" : @(width), @"height" : @(height), @"notch" : @(notch), @"notchHeight" : @(inset),
              @"maxHeight" : @(NSMaxY(frame) - height - NSMinY(screen.visibleFrame) - 8),
              @"lowPower" : @(NSProcessInfo.processInfo.lowPowerModeEnabled)};
  // Cover the hairline macOS draws on the first point of a lone tiled window.
  [_strip setFrame:NSMakeRect(NSMinX(frame), NSMaxY(frame) - height - 1, width, height + 1) display:YES];
  if (_placement) [_sheet setFrame:frameIn(frame, _placement) display:YES];
  [_sky setFrame:frame display:YES];
  for (BarWindow *window in @[_strip, _sheet, _sky]) {
    [window call:@"bar.screen(measures)" with:@{@"measures" : _screen}];
  }
}

// Comes on a thread of its own.
- (void)powerModeChanged:(NSNotification *)notification {
  dispatch_async(dispatch_get_main_queue(), ^{
    [self layout];
  });
}

- (void)screenChanged:(NSNotification *)notification {
  [self layout];
  [self refresh:@"spaces"];
}

- (void)woke:(NSNotification *)notification {
  // WebKit's clock and countdowns stood still while the Mac slept.
  [self layout];
  [self refresh:@"all"];
}

- (void)spacesChanged:(NSNotification *)notification {
  [self refresh:@"spaces"];
}

- (void)glass:(NSArray<NSDictionary *> *)rects {
  // The page already sends each frame of the animation.
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  NSView *content = _strip.contentView;
  NSUInteger index = 0;
  for (NSDictionary *rect in rects) {
    if (index == _glass.count) {
      NSVisualEffectView *view = [NSVisualEffectView new];
      view.blendingMode = NSVisualEffectBlendingModeBehindWindow;
      view.state = NSVisualEffectStateActive;
      view.material = NSVisualEffectMaterialHUDWindow;
      view.wantsLayer = YES;
      [content addSubview:view positioned:NSWindowBelow relativeTo:_strip.web];
      view.layer.masksToBounds = YES;
      [_glass addObject:view];
    }
    NSVisualEffectView *view = _glass[index++];
    view.frame = frameIn(content.bounds, rect);
    view.layer.cornerRadius = [rect[@"radius"] doubleValue];
    view.hidden = NO;
  }
  while (index < _glass.count) _glass[index++].hidden = YES;
  [CATransaction commit];
}

- (void)icons:(NSArray<NSString *> *)ids {
  dispatch_async(_icons, ^{
    for (NSString *bundleID in ids) @autoreleasepool {
      NSString *url = iconURL(bundleID);
      if (!url) continue;
      dispatch_async(dispatch_get_main_queue(), ^{
        [self->_strip call:@"bar.icon(id, url)" with:@{@"id" : bundleID, @"url" : url}];
      });
    }
  });
}

#pragma mark Opening and closing

- (void)commandReceived:(NSNotification *)notification {
  NSArray<NSString *> *words = [notification.object componentsSeparatedByString:@" "];
  if (words.count != 2) return;
  if ([words[0] isEqualToString:@"refresh"]) {
    [self refresh:words[1]];
  } else if ([words[0] isEqualToString:@"toggle"] || [words[0] isEqualToString:@"show"]) {
    [self open:words[1] right:nil toggle:[words[0] isEqualToString:@"toggle"]];
  }
}

- (void)open:(NSString *)widget right:(NSNumber *)right toggle:(BOOL)toggle {
  BOOL sameClick = [widget isEqualToString:_dismissedWidget] &&
                   NSProcessInfo.processInfo.systemUptime - _dismissedAt < DismissingClickSeconds;
  _dismissedWidget = nil;
  if (toggle && sameClick) return;
  if (toggle && [widget isEqualToString:_pending ?: _widget]) {
    [self closePanel];
    return;
  }
  _pending = widget;
  _right = right;
  if (!_globalClicks) {
    // A global monitor sees only other programs. A click on the strip is ours.
    NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    __weak Controller *weakSelf = self;
    __weak NSWindow *sheet = _sheet;
    _globalClicks = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(__unused NSEvent *event) {
      [weakSelf dismissByClick];
    }];
    _localClicks = [NSEvent addLocalMonitorForEventsMatchingMask:clicks handler:^NSEvent *(NSEvent *event) {
      if (event.window != sheet) [weakSelf dismissByClick];
      return event;
    }];
  }
  [self presentPanel];
  [self refresh:widget];
}

- (void)presentPanel {
  if (!_pending || _closing || !_sheet.ready || !_strip.ready) return;
  if (!_right) {
    // A key press has no click position. Ask the strip where that item is now.
    NSString *name = _pending;
    [_strip.web callAsyncJavaScript:@"return bar.right(name)" arguments:@{@"name" : name}
                            inFrame:nil inContentWorld:WKContentWorld.pageWorld
                  completionHandler:^(id right, NSError *error) {
                    if (self->_pending != name || self->_right) return;
                    if (error) NSLog(@"Cannot locate %@: %@", name, error.localizedDescription);
                    self->_right = right ?: @8;
                    [self presentPanel];
                  }];
    return;
  }
  _widget = _pending;
  _pending = nil;
  [_strip call:@"bar.opened(name)" with:@{@"name" : _widget}];
  [_sheet call:@"bar.open(name, right)" with:@{@"name" : _widget, @"right" : _right}];
}

- (void)place:(NSDictionary *)placement {
  _placement = placement;
  _sheet.keyboard = [placement[@"keyboard"] boolValue];
  if (!_sheet.keyboard && _sheet.keyWindow) [_sheet orderOut:nil];
  [_sheet setFrame:frameIn(NSScreen.screens.firstObject.frame, placement) display:YES];
  if (_sheet.keyboard && !_sheet.keyWindow) {
    [_sheet makeKeyAndOrderFront:nil];
    [_sheet makeFirstResponder:_sheet.web];
  } else if (!_sheet.visible) {
    [_sheet orderFrontRegardless];
  }
  [_sheet hover:_sheet.mouseLocationOutsideOfEventStream];
}

- (void)hide {
  _placement = nil;
  _sheet.keyboard = NO;
  [_sheet orderOut:nil];
}

- (void)dismissByClick {
  if (!_widget && !_pending) return;
  _dismissedWidget = _pending ?: _widget;
  _dismissedAt = NSProcessInfo.processInfo.systemUptime;
  [self closePanel];
}

- (void)windowDidResignKey:(NSNotification *)notification {
  if (!_sheet.keyboard) return;
  if (NSEvent.pressedMouseButtons)
    [self dismissByClick];
  else
    [self closePanel];
}

- (void)clearPanel {
  _widget = _pending = nil;
  if (_globalClicks) [NSEvent removeMonitor:_globalClicks];
  if (_localClicks) [NSEvent removeMonitor:_localClicks];
  _globalClicks = _localClicks = nil;
  [_strip call:@"bar.opened(null)" with:nil];
}

- (void)closePanel {
  if (!_widget && !_pending) return;
  if (_widget) {
    // Wait for this panel's `closed` before opening the next one. Otherwise
    // the reply can clear the item the user has just clicked.
    _closing = YES;
    [_sheet call:@"bar.close()" with:nil];
  }
  [self clearPanel];
}

#pragma mark Pages

- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
  // Only the two local pages may have a bridge to commands.
  BarWindow *window = (BarWindow *)web.window;
  BOOL local = action.targetFrame.mainFrame && action.request.URL.fileURL &&
               [action.request.URL.path isEqualToString:window.file.path];
  decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web {
  // macOS ends idle web content when memory is short.
  BarWindow *window = (BarWindow *)web.window;
  if (window == _sheet) {
    _closing = NO;
    [self clearPanel];
    [self hide];
  } else if (window == _strip) {
    [self glass:@[]];
  }
  [window loadPage];
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message {
  if (!message.frameInfo.mainFrame) return;
  BarWindow *window = (BarWindow *)message.webView.window;
  NSDictionary *body = message.body;
  NSString *type = body[@"type"];
  if ([type isEqualToString:@"ready"]) {
    [window pageReady:_screen widgets:_widgets];
    if (window == _strip) {
      if (_news) [_strip call:@"bar.told(message)" with:@{@"message" : _news}];
      if (_widget) [_strip call:@"bar.opened(name)" with:@{@"name" : _widget}];
    }
    [self presentPanel];
  } else if ([type isEqualToString:@"run"]) {
    [self send:@{@"run" : body[@"id"], @"command" : body[@"command"]}];
  } else if ([type isEqualToString:@"open"]) {
    [self open:body[@"widget"] right:body[@"right"] toggle:YES];
  } else if ([type isEqualToString:@"glass"]) {
    [self glass:body[@"rects"]];
  } else if ([type isEqualToString:@"icons"]) {
    [self icons:body[@"ids"]];
  } else if ([type isEqualToString:@"place"]) {
    [self place:body];
  } else if ([type isEqualToString:@"hide"]) {
    [self hide];
  } else if ([type isEqualToString:@"closed"]) {
    if (!_closing) [self clearPanel]; // Escape or an action in the page
    _closing = NO;
    [self presentPanel];
  } else if ([type isEqualToString:@"tell"]) {
    _news = body;
    [_strip call:@"bar.told(message)" with:@{@"message" : body}];
  } else if ([type isEqualToString:@"sound"]) {
    [[NSSound soundNamed:@"Glass"] play];
  } else if ([type isEqualToString:@"log"]) {
    NSLog(@"%@: %@", window.file.lastPathComponent, body[@"text"]);
  }
}

#pragma mark Feed

- (void)startFeed {
  NSTask *task = [NSTask new];
  task.executableURL = _feed;
  task.arguments = @[@"serve"];
  NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
  task.standardInput = input;
  task.standardOutput = output;
  task.standardError = NSFileHandle.fileHandleWithStandardError;
  NSError *error = nil;
  if (![task launchAndReturnError:&error]) {
    NSLog(@"Cannot start feed: %@", error.localizedDescription);
    [self restartFeed];
    return;
  }
  _child = task;
  NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
  NSFileHandle *reader = output.fileHandleForReading;
  int fd = reader.fileDescriptor;
  fcntl(fd, F_SETFL, O_NONBLOCK);
  NSMutableData *partial = [NSMutableData new];
  dispatch_queue_t reads = dispatch_queue_create("mac-bar.reads", DISPATCH_QUEUE_SERIAL);
  dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, reads);
  dispatch_source_set_event_handler(source, ^{
    if (![self readAvailable:fd partial:partial]) dispatch_source_cancel(source);
  });
  // A command can outlive the feed and keep its pipe open. On exit, take
  // any last complete lines without waiting for that command to finish.
  dispatch_source_set_cancel_handler(source, ^{
    [self readAvailable:fd partial:partial];
    [reader closeAndReturnError:nil];
    [input.fileHandleForWriting closeAndReturnError:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_child = nil;
      for (NSString *run in self->_runs) [self lostRun:run];
      [self->_runs removeAllObjects];
      if (NSProcessInfo.processInfo.systemUptime - started >= 60) self->_restartDelay = 0;
      [self restartFeed];
    });
  });
  dispatch_activate(source);
  task.terminationHandler = ^(NSTask *child) {
    NSLog(@"Feed exited with status %d", child.terminationStatus);
    dispatch_source_cancel(source);
  };
}

- (void)restartFeed {
  _restartDelay = MIN(60, MAX(1, _restartDelay * 2));
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, _restartDelay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [self startFeed];
  });
}

- (BOOL)readAvailable:(int)fd partial:(NSMutableData *)partial {
  char bytes[16384];
  for (;;) {
    ssize_t count = read(fd, bytes, sizeof(bytes));
    if (count == 0) return NO;
    if (count < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN) return YES;
      NSLog(@"Cannot read feed: %s", strerror(errno));
      return NO;
    }
    [self consume:bytes length:count partial:partial];
  }
}

- (void)consume:(const char *)start length:(NSUInteger)length partial:(NSMutableData *)partial {
  // A read can end even in the middle of a UTF-8 character.
  const char *end = start + length;
  while (start < end) {
    const char *newline = memchr(start, '\n', end - start);
    [partial appendBytes:start length:(newline ?: end) - start];
    if (!newline) return;
    NSDictionary *message = [NSJSONSerialization JSONObjectWithData:partial options:0 error:nil];
    if ([message isKindOfClass:NSDictionary.class]) {
      NSString *widget = message[@"widget"], *run = message[@"run"];
      NSString *line = [[NSString alloc] initWithData:partial encoding:NSUTF8StringEncoding];
      dispatch_async(dispatch_get_main_queue(), ^{
        if (widget) self->_widgets[widget] = line;
        if (run) [self->_runs removeObject:run];
        [self->_strip receive:line widget:widget];
        [self->_sheet receive:line widget:widget];
        if (widget) [self->_sky receive:line widget:widget];
      });
    } else {
      NSLog(@"Invalid JSON from feed");
    }
    partial.length = 0;
    start = newline + 1;
  }
}

// Do not repeat an action whose reply was lost, or leave its button waiting.
- (void)lostRun:(NSString *)run {
  NSDictionary *reply = @{@"run" : run, @"error" : @"The feed stopped. No result was received."};
  NSData *data = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
  NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  [_strip receive:line widget:nil];
  [_sheet receive:line widget:nil];
}

- (void)send:(NSDictionary *)message {
  NSFileHandle *input = [_child.standardInput fileHandleForWriting];
  NSString *run = message[@"run"];
  if (!input) {
    if (run) [self lostRun:run];
    return;
  }
  if (run) [_runs addObject:run];
  // A busy feed must not hold up the next frame or key press.
  dispatch_async(_writes, ^{
    NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:message options:0 error:nil] mutableCopy];
    [data appendBytes:"\n" length:1];
    NSError *error = nil;
    if (![input writeData:data error:&error]) NSLog(@"Cannot write to feed: %@", error.localizedDescription);
  });
}

- (void)refresh:(NSString *)name {
  [self send:@{@"refresh" : name}];
}
@end

// Without an Edit menu, Command-C, -V, -X, -A and -Z do nothing in the fields.
static NSMenu *editMenu(void) {
  NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
  [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
  [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
  [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
  NSMenuItem *editItem = [NSMenuItem new];
  editItem.submenu = edit;
  NSMenu *menu = [NSMenu new];
  [menu addItem:editItem];
  return menu;
}

int main(void) {
  @autoreleasepool {
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    NSString *verb = arguments.count > 1 ? arguments[1] : @"";
    if ([verb isEqualToString:@"serve"] && arguments.count == 4) {
      signal(SIGPIPE, SIG_IGN); // the feed can exit between a click and the write
      NSApplication *application = NSApplication.sharedApplication;
      application.activationPolicy = NSApplicationActivationPolicyAccessory;
      application.mainMenu = editMenu();
      NSURL *pages = [NSURL fileURLWithPath:arguments[2] isDirectory:YES];
      NSURL *feed = [NSURL fileURLWithPath:arguments[3]];
      Controller *controller = [[Controller alloc] initWithPages:pages feed:feed];
      [application run];
      (void)controller;
      return 0;
    }
    if (arguments.count == 3 && [@[@"toggle", @"show", @"refresh"] containsObject:verb]) {
      [NSDistributedNotificationCenter.defaultCenter
          postNotificationName:CommandNotification
                        object:[NSString stringWithFormat:@"%@ %@", verb, arguments[2]]
                      userInfo:nil
                       options:NSDistributedNotificationDeliverImmediately];
      return 0;
    }
    fprintf(stderr, "usage: mac-bar serve PAGE_DIR FEED_PROGRAM\n"
                    "       mac-bar toggle|show|refresh NAME\n");
    return 2;
  }
}
