// The panel behind the macOS bar's items. SketchyBar's own popups are lists of
// text labels: they cannot scroll, take text or hold two targets in one row.
// This process keeps one hidden borderless window with panel.html in it and
// shows it under the clicked bar item.
//
//   bar-panel serve HTML PLUGIN SKETCHYBAR MODEL_DIR   the launchd agent
//   bar-panel toggle|show WIDGET                       what clicks and keys run
//
// PLUGIN (widgets.py) owns the content: each of its runs leaves the widget's
// model in MODEL_DIR/WIDGET.json, and a row's action is one more PLUGIN run.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

static NSString *const CommandNotification = @"com.tomkoreny.bar-panel.command";
static const CGFloat GapBelowBar = 6;
static const CGFloat ScreenMargin = 8;
static const CGFloat MaxHeight = 640;
// A click on the bar item of an open panel dismisses it on mouse down and
// arrives as a toggle after mouse up; that toggle must not open it again.
static const NSTimeInterval DismissingClickSeconds = 0.5;

@interface KeyPanel : NSPanel
@end

@implementation KeyPanel
// Borderless windows refuse the keyboard by default.
- (BOOL)canBecomeKeyWindow {
  return YES;
}
@end

@interface Controller : NSObject <WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate>
@end

@implementation Controller {
  NSString *_html, *_plugin, *_sketchybar, *_modelDir;
  KeyPanel *_panel;
  WKWebView *_web;
  BOOL _pageReady;

  NSString *_widget; // the open panel's, nil while closed
  NSString *_item;
  NSRect _anchor; // the bar item, from the top left of the main display
  NSString *_shownModel;
  NSTimer *_modelTimer;
  id _clickMonitor;

  NSString *_dismissedWidget;
  NSTimeInterval _dismissedAt;
}

- (instancetype)initWithArguments:(NSArray<NSString *> *)arguments {
  if (!(self = [super init])) return nil;
  _html = [NSString stringWithContentsOfFile:arguments[0] encoding:NSUTF8StringEncoding error:nil];
  _plugin = arguments[1];
  _sketchybar = arguments[2];
  _modelDir = arguments[3];

  WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
  [configuration.userContentController addScriptMessageHandler:self name:@"bar"];
  _web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 400, 200) configuration:configuration];
  _web.navigationDelegate = self;
  [_web setValue:@NO forKey:@"drawsBackground"];

  _panel = [[KeyPanel alloc] initWithContentRect:_web.frame
                                       styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
  _panel.contentView = _web;
  _panel.delegate = self;
  _panel.opaque = NO;
  _panel.backgroundColor = NSColor.clearColor;
  _panel.hasShadow = YES;
  _panel.hidesOnDeactivate = NO;
  _panel.level = NSPopUpMenuWindowLevel;
  _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                              NSWindowCollectionBehaviorFullScreenAuxiliary |
                              NSWindowCollectionBehaviorIgnoresCycle;
  _panel.animationBehavior = NSWindowAnimationBehaviorNone;

  [NSDistributedNotificationCenter.defaultCenter
             addObserver:self
                selector:@selector(commandReceived:)
                    name:CommandNotification
                  object:nil
      suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
  [self loadPage];
  return self;
}

- (void)loadPage {
  _pageReady = NO;
  [_web loadHTMLString:_html baseURL:nil];
}

- (void)webView:(WKWebView *)web didFinishNavigation:(WKNavigation *)navigation {
  _pageReady = YES;
  if (_widget) [self showPage]; // asked for while the page was loading
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web {
  // macOS ends idle web content when memory is short.
  [self close];
  [self loadPage];
}

#pragma mark Opening and closing

- (void)commandReceived:(NSNotification *)notification {
  // "toggle|show WIDGET ITEM"; ITEM is the bar item to open under.
  NSArray<NSString *> *words = [notification.object componentsSeparatedByString:@" "];
  if (words.count != 3) return;
  NSString *widget = words[1];
  if ([words[0] isEqualToString:@"toggle"]) {
    BOOL sameClick = [widget isEqualToString:_dismissedWidget] &&
                     NSProcessInfo.processInfo.systemUptime - _dismissedAt < DismissingClickSeconds;
    _dismissedWidget = nil;
    if (sameClick) return;
    if ([widget isEqualToString:_widget]) {
      [self close];
      return;
    }
  }
  [self open:widget item:words[2]];
}

- (void)open:(NSString *)widget item:(NSString *)item {
  _widget = widget;
  _item = item;
  _anchor = [self frameOfItem:item];
  _shownModel = [self model];
  if (_pageReady) [self showPage];

  __weak Controller *weakSelf = self;
  if (!_modelTimer) {
    _modelTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                  repeats:YES
                                                    block:^(NSTimer *timer) {
                                                      [weakSelf updateModel];
                                                    }];
  }
  if (!_clickMonitor) {
    // Reports clicks in other processes only, so none inside the panel.
    _clickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown
                                                           handler:^(NSEvent *event) {
                                                             [weakSelf dismissByClick];
                                                           }];
  }
  // The stored model shows at once; this brings it up to date.
  [self runPlugin:@[ widget ]
       completion:^(NSString *error) {
         [weakSelf updateModel];
       }];
}

- (void)showPage {
  [_web callAsyncJavaScript:@"panel.show(widget, model, maxHeight)"
                  arguments:@{
                    @"widget" : _widget,
                    @"model" : _shownModel ?: @"",
                    @"maxHeight" : @([self maxHeight]),
                  }
                    inFrame:nil
             inContentWorld:WKContentWorld.pageWorld
          completionHandler:nil];
}

- (void)dismissByClick {
  if (!_widget) return;
  _dismissedWidget = _widget;
  _dismissedAt = NSProcessInfo.processInfo.systemUptime;
  [self close];
}

- (void)windowDidResignKey:(NSNotification *)notification {
  if (NSEvent.pressedMouseButtons)
    [self dismissByClick];
  else
    [self close];
}

- (void)close {
  if (!_widget) return;
  _widget = nil;
  [_modelTimer invalidate];
  _modelTimer = nil;
  [NSEvent removeMonitor:_clickMonitor];
  _clickMonitor = nil;
  [_panel orderOut:nil];
}

#pragma mark Placement

- (NSRect)frameOfItem:(NSString *)item {
  NSTask *task = [NSTask new];
  task.executableURL = [NSURL fileURLWithPath:_sketchybar];
  task.arguments = @[ @"--query", item ];
  NSPipe *output = [NSPipe pipe];
  task.standardOutput = output;
  if ([task launchAndReturnError:nil]) {
    NSData *data = [output.fileHandleForReading readDataToEndOfFile];
    id reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    id frames = [reply isKindOfClass:NSDictionary.class] ? reply[@"bounding_rects"] : nil;
    if ([frames isKindOfClass:NSDictionary.class]) {
      for (NSDictionary *frame in [frames allValues]) {
        CGFloat x = [frame[@"origin"][0] doubleValue], width = [frame[@"size"][0] doubleValue];
        // Hidden items sit far off screen.
        if (x >= 0) return NSMakeRect(x, 0, width, [frame[@"size"][1] doubleValue]);
      }
    }
  }
  // An item hidden while it has nothing to count still opens from its key.
  return NSMakeRect(NSWidth(NSScreen.screens[0].frame) - ScreenMargin, 0, 0, 38);
}

- (CGFloat)maxHeight {
  CGFloat available = NSHeight(NSScreen.screens[0].visibleFrame) - NSMaxY(_anchor) - GapBelowBar - ScreenMargin;
  return MIN(MaxHeight, available);
}

- (void)placeWithSize:(NSSize)size {
  if (!_widget) return;
  NSRect screen = NSScreen.screens[0].frame;
  CGFloat x = MIN(NSMaxX(_anchor), NSWidth(screen) - ScreenMargin) - size.width;
  CGFloat y = NSHeight(screen) - NSMaxY(_anchor) - GapBelowBar - size.height;
  [_panel setFrame:NSMakeRect(MAX(x, ScreenMargin), y, size.width, size.height) display:YES];
  if (!_panel.visible) {
    [_panel makeKeyAndOrderFront:nil];
    [_panel makeFirstResponder:_web];
  }
  [_panel invalidateShadow];
}

#pragma mark Content

- (NSString *)model {
  NSString *path = [_modelDir stringByAppendingPathComponent:[_widget stringByAppendingString:@".json"]];
  return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

- (void)updateModel {
  if (!_widget || !_pageReady) return;
  NSString *model = [self model];
  if (!model || [model isEqualToString:_shownModel]) return;
  _shownModel = model;
  [_web callAsyncJavaScript:@"panel.update(model)"
                  arguments:@{@"model" : model}
                    inFrame:nil
             inContentWorld:WKContentWorld.pageWorld
          completionHandler:nil];
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message {
  NSDictionary *body = message.body;
  NSString *type = body[@"type"];
  if ([type isEqualToString:@"size"]) {
    [self placeWithSize:NSMakeSize([body[@"width"] doubleValue], [body[@"height"] doubleValue])];
  } else if ([type isEqualToString:@"close"]) {
    [self close];
  } else if ([type isEqualToString:@"run"]) {
    if ([body[@"close"] boolValue]) [self close];
    NSNumber *run = body[@"id"];
    __weak Controller *weakSelf = self;
    [self runPlugin:body[@"command"]
         completion:^(NSString *error) {
           [weakSelf finishRun:run error:error];
         }];
  }
}

- (void)finishRun:(NSNumber *)run error:(NSString *)error {
  [self updateModel];
  [_web callAsyncJavaScript:@"panel.finished(run, error)"
                  arguments:@{@"run" : run, @"error" : error}
                    inFrame:nil
             inContentWorld:WKContentWorld.pageWorld
          completionHandler:nil];
}

// Calls back on the main thread with what a failed run printed, or "".
- (void)runPlugin:(NSArray<NSString *> *)arguments completion:(void (^)(NSString *error))completion {
  NSTask *task = [NSTask new];
  task.executableURL = [NSURL fileURLWithPath:_plugin];
  task.arguments = arguments;
  NSPipe *errors = [NSPipe pipe];
  task.standardInput = NSFileHandle.fileHandleWithNullDevice;
  task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
  task.standardError = errors;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSError *launchError = nil;
    NSString *message = @"";
    if ([task launchAndReturnError:&launchError]) {
      NSData *data = [errors.fileHandleForReading readDataToEndOfFile];
      [task waitUntilExit];
      if (task.terminationStatus != 0) {
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        message = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!message.length) message = @"That did not work";
      }
    } else {
      message = launchError.localizedDescription;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      completion(message);
    });
  });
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

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    NSString *verb = argc > 1 ? arguments[1] : @"";

    if ([verb isEqualToString:@"serve"] && argc == 6) {
      NSApplication *application = NSApplication.sharedApplication;
      application.activationPolicy = NSApplicationActivationPolicyAccessory;
      application.mainMenu = editMenu();
      Controller *controller = [[Controller alloc] initWithArguments:[arguments subarrayWithRange:NSMakeRange(2, 4)]];
      [application run];
      (void)controller;
      return 0;
    }

    if (([verb isEqualToString:@"toggle"] || [verb isEqualToString:@"show"]) && argc == 3) {
      // SketchyBar names the clicked item in $NAME; a key press names none.
      NSString *item = NSProcessInfo.processInfo.environment[@"NAME"];
      if (!item.length) item = [arguments[2] isEqualToString:@"ai"] ? @"ai.0" : arguments[2];
      [NSDistributedNotificationCenter.defaultCenter
          postNotificationName:CommandNotification
                        object:[NSString stringWithFormat:@"%@ %@ %@", verb, arguments[2], item]
                      userInfo:nil
                       options:NSDistributedNotificationDeliverImmediately];
      return 0;
    }

    fprintf(stderr, "usage: bar-panel serve HTML PLUGIN SKETCHYBAR MODEL_DIR\n"
                    "       bar-panel toggle|show WIDGET\n");
    return 2;
  }
}
