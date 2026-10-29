// Slap Down HUD: a small glass panel on the desktop that keeps an eye on
// sumoslapdown.com. The site, the backend, sumo-api, the basho and its clock,
// the hourly results import and the players' teams; with the admin key, the
// site's usage, PIN reset requests and new feedback too. A menu bar dot goes
// amber or red when something needs Sean.
//
// Built by hud/build.sh with the Command Line Tools' clang (this Mac's swiftc
// can't import Foundation). Gentle on the Supabase free plan's 500K calls a
// month: whatsNew and the site every 2 minutes, the backend's health and the
// player list every 5, sumo-api every 15, the basho calendar (gg-basho.js)
// every 6 hours; PIN resets and feedback every 10 minutes and usage every 20.
// About 50K calls a month.
//
// The admin key lives in the login keychain, typed in by Sean through the menu.
// The backend locks admin out for five minutes after eight wrong keys, so the
// HUD checks a key with one call before any other, and stops asking for good
// the moment a key is refused, until a new one is entered.
//
//   SlapDownHUD --snapshot out.png [--api URL --admin-key KEY]
//       load everything once, draw the panel to a PNG and quit (for checking a
//       change; --api and --admin-key are for a local stand-in backend)
//   SlapDownHUD --keychain-selftest
//       store, read back and delete a throwaway keychain item

#import <Cocoa/Cocoa.h>
#import <Security/Security.h>

static NSString *const kSite = @"https://sumoslapdown.com";
static NSString *const kAPI = @"https://ulzbcqnvltbioajvgvrr.supabase.co/functions/v1/api";
static NSString *const kKeychainService = @"com.sumoslapdown.hud";
static const CGFloat kWidth = 312, kPad = 14, kIndent = 16;   // kIndent: where the lines under a row start, under its label

typedef NS_ENUM(NSInteger, Level) { LUnknown, LGood, LWarn, LBad };
typedef NS_ENUM(NSInteger, Admin) { AdminNone, AdminChecking, AdminOK, AdminRefused, AdminLocked };

static NSColor *Tint(Level l) {
    switch (l) {
        case LGood: return [NSColor colorWithSRGBRed:0.27 green:0.80 blue:0.45 alpha:1];
        case LWarn: return [NSColor colorWithSRGBRed:0.98 green:0.72 blue:0.10 alpha:1];
        case LBad:  return [NSColor colorWithSRGBRed:1.00 green:0.38 blue:0.33 alpha:1];
        default:    return [NSColor colorWithWhite:0.6 alpha:1];
    }
}

static id JSON(NSData *d) { return d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil; }

static NSDate *ISO(id s) {
    if (![s isKindOfClass:NSString.class] || ![s length]) return nil;
    static NSISO8601DateFormatter *frac, *plain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        frac = [NSISO8601DateFormatter new];
        frac.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        plain = [NSISO8601DateFormatter new];
        plain.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    return [frac dateFromString:s] ?: [plain dateFromString:s];
}

/* 8d 21h 04m · 3h 05m · 42m 10s */
static NSString *Span(NSTimeInterval s) {
    long t = (long)MAX(0, s), d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60, sec = t % 60;
    if (d) return [NSString stringWithFormat:@"%ldd %ldh %02ldm", d, h, m];
    if (h) return [NSString stringWithFormat:@"%ldh %02ldm", h, m];
    return [NSString stringWithFormat:@"%ldm %02lds", m, sec];
}

static NSString *Ago(NSTimeInterval s) {
    if (s < 90) return @"just now";
    if (s < 5400) return [NSString stringWithFormat:@"%.0f min ago", s / 60];
    if (s < 172800) return [NSString stringWithFormat:@"%.0f h ago", s / 3600];
    return [NSString stringWithFormat:@"%.0f days ago", s / 86400];
}

static NSString *Num(id n) {
    static NSNumberFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ f = [NSNumberFormatter new]; f.numberStyle = NSNumberFormatterDecimalStyle; });
    return [f stringFromNumber:@([n respondsToSelector:@selector(integerValue)] ? [n integerValue] : 0)];
}

static NSString *Str(id s) { return [s isKindOfClass:NSString.class] ? s : @""; }

/* "Kyushu" from "Kyushu 2026" */
static NSString *First(NSString *name) { return [name componentsSeparatedByString:@" "].firstObject ?: name; }

/* ---- the keychain ------------------------------------------------------------------- */

static NSDictionary *KeyQuery(NSString *account) {
    return @{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService: kKeychainService,
              (__bridge id)kSecAttrAccount: account };
}

static NSString *KeychainGet(NSString *account) {
    NSMutableDictionary *q = [KeyQuery(account) mutableCopy];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess || !out) return nil;
    return [[NSString alloc] initWithData:(__bridge_transfer NSData *)out encoding:NSUTF8StringEncoding];
}

/* Replaces the item; an empty value just deletes it. */
static BOOL KeychainSet(NSString *account, NSString *value) {
    SecItemDelete((__bridge CFDictionaryRef)KeyQuery(account));
    if (!value.length) return YES;
    NSMutableDictionary *a = [KeyQuery(account) mutableCopy];
    a[(__bridge id)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    a[(__bridge id)kSecAttrLabel] = @"Slap Down HUD";
    return SecItemAdd((__bridge CFDictionaryRef)a, NULL) == errSecSuccess;
}

/* ---- pieces of the panel ------------------------------------------------------------ */

@interface Dot : NSView
@property (nonatomic) Level level;
@end
@implementation Dot
- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 8, 8)])) {
        [self.widthAnchor constraintEqualToConstant:8].active = YES;
        [self.heightAnchor constraintEqualToConstant:8].active = YES;
    }
    return self;
}
- (void)setLevel:(Level)level { _level = level; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    [Tint(self.level) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds, 0.5, 0.5)] fill];
}
@end

/* Fourteen days of visitors as little bars, today's in green. */
@interface Spark : NSView
@property (copy, nonatomic) NSArray<NSNumber *> *values;
@end
@implementation Spark
- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 112, 16)])) {
        [self.widthAnchor constraintEqualToConstant:112].active = YES;
        [self.heightAnchor constraintEqualToConstant:16].active = YES;
    }
    return self;
}
- (void)setValues:(NSArray<NSNumber *> *)values {
    if ([_values isEqualToArray:values]) return;
    _values = [values copy];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)r {
    NSUInteger n = self.values.count;
    if (!n) return;
    double top = 1;
    for (NSNumber *v in self.values) top = MAX(top, v.doubleValue);
    CGFloat gap = 2, w = (self.bounds.size.width - gap * (n - 1)) / n, H = self.bounds.size.height;
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat h = MAX(1.5, H * self.values[i].doubleValue / top);
        [(i == n - 1 ? Tint(LGood) : [NSColor colorWithWhite:1 alpha:0.32]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(i * (w + gap), 0, w, h) xRadius:1 yRadius:1] fill];
    }
}
@end

static NSTextField *Text(NSString *s, NSFont *font, NSColor *color) {
    NSTextField *t = [NSTextField labelWithString:s];
    t.font = font;
    t.textColor = color;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    [t setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                forOrientation:NSLayoutConstraintOrientationHorizontal];
    return t;
}

static NSTextField *Note(void) {
    NSTextField *t = [NSTextField wrappingLabelWithString:@""];
    t.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    t.preferredMaxLayoutWidth = kWidth - 2 * kPad;
    t.hidden = YES;
    return t;
}

static NSView *Divider(void) {
    NSBox *b = [NSBox new];
    b.boxType = NSBoxSeparator;
    [b.heightAnchor constraintEqualToConstant:1].active = YES;
    return b;
}

@interface Row : NSObject
@property (strong) NSStackView *view;
@property (strong) Dot *dot;
@property (strong) NSTextField *value;
@end
@implementation Row
+ (instancetype)named:(NSString *)name {
    return [self named:name with:nil];
}
/* extra: a view that stands in for the value text (the visitors' bars) */
+ (instancetype)named:(NSString *)name with:(NSView *)extra {
    Row *r = [Row new];
    r.dot = [Dot new];
    NSTextField *k = Text(name, [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold], [NSColor colorWithWhite:1 alpha:0.5]);
    [k.widthAnchor constraintEqualToConstant:64].active = YES;
    r.value = Text(@"…", [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], [NSColor colorWithWhite:1 alpha:0.92]);
    r.view = [NSStackView stackViewWithViews:extra ? @[r.dot, k, extra, r.value] : @[r.dot, k, r.value]];
    r.view.spacing = 8;
    r.view.alignment = NSLayoutAttributeCenterY;
    return r;
}
- (void)set:(NSString *)text level:(Level)level {
    if (![self.value.stringValue isEqualToString:text]) self.value.stringValue = text;
    if (self.dot.level != level) self.dot.level = level;
}
@end

/* One-liners tucked under a row, lined up with its label: who's waiting, what was said. */
@interface Lines : NSObject
@property (strong) NSStackView *view, *list;
@property (copy) NSArray<NSString *> *shown;
@end
@implementation Lines
+ (instancetype)make {
    Lines *l = [Lines new];
    l.list = [NSStackView new];
    l.list.orientation = NSUserInterfaceLayoutOrientationVertical;
    l.list.alignment = NSLayoutAttributeLeading;
    l.list.spacing = 2;
    [l.list.widthAnchor constraintEqualToConstant:kWidth - 2 * kPad - kIndent].active = YES;
    NSView *indent = [NSView new];
    [indent.widthAnchor constraintEqualToConstant:kIndent - 8].active = YES;
    l.view = [NSStackView stackViewWithViews:@[indent, l.list]];
    l.view.alignment = NSLayoutAttributeTop;
    l.view.hidden = YES;
    return l;
}
- (void)set:(NSArray<NSString *> *)texts {
    if ([self.shown isEqualToArray:texts]) return;
    self.shown = texts;
    for (NSView *v in self.list.arrangedSubviews.copy) [v removeFromSuperview];
    for (NSString *t in texts)
        [self.list addArrangedSubview:Text(t, [NSFont systemFontOfSize:11], [NSColor colorWithWhite:1 alpha:0.62])];
    self.view.hidden = texts.count == 0;
}
@end

/* A panel that floats without ever taking focus from the app you're in. */
@interface Panel : NSPanel
@end
@implementation Panel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface Basho : NSObject
@property (copy) NSString *name;
@property (strong) NSDate *banzuke, *start, *end;
@end
@implementation Basho
@end

static NSImage *RoundedMask(CGFloat r) {
    NSImage *m = [NSImage imageWithSize:NSMakeSize(2 * r + 1, 2 * r + 1) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [NSColor.blackColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:r yRadius:r] fill];
        return YES;
    }];
    m.capInsets = NSEdgeInsetsMake(r, r, r, r);
    m.resizingMode = NSImageResizingModeStretch;
    return m;
}

/* ---- the app ------------------------------------------------------------------------ */

@interface App : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) Panel *panel;
@property (strong) NSVisualEffectView *glass;
@property (strong) NSStackView *stack;
@property (strong) NSStatusItem *item;
@property (strong) Dot *overall;
@property (strong) NSTextField *age, *alert, *adminNote;
@property (strong) Row *site, *backend, *sumo, *basho, *import, *players, *teams;
@property (strong) Row *today, *week, *trend, *resetsRow, *feedbackRow;
@property (strong) Spark *spark;
@property (strong) Lines *resetLines, *feedbackLines;
@property (strong) NSView *usageRule, *adminRule;
@property (strong) NSURLSession *http;
@property (strong) NSDateFormatter *clock;
@property (copy) NSString *api, *snapshot;
@property (nonatomic) NSInteger pending;
// what the last checks found
@property (strong) NSDictionary *news, *health, *stats;
@property (strong) NSArray<NSDictionary *> *users, *resets, *feedback;
@property (strong) NSArray<Basho *> *calendar;
@property (nonatomic) Level siteLevel, apiLevel, sumoLevel;
@property (nonatomic) double apiMs;
@property (copy) NSString *siteText, *apiText, *sumoText, *adminError;
@property (strong) NSDate *checked, *statsAt, *adminRetryAt;
// the admin key: never shown, never logged
@property (copy) NSString *adminKey;
@property (nonatomic) Admin adminState;
@end

@implementation App

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = 20;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    self.http = [NSURLSession sessionWithConfiguration:c];
    self.clock = [NSDateFormatter new];
    self.clock.dateFormat = @"h:mm a";
    if (!self.api) self.api = kAPI;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"onTop": @YES, @"shown": @YES }];
    if (!self.snapshot) self.adminKey = KeychainGet(@"admin-key");
    self.adminState = self.adminKey.length ? AdminChecking : AdminNone;

    [self buildPanel];
    [self refreshAll];
    if (self.snapshot) {             // never wait forever on a slow answer
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self finishSnapshot]; });
        return;
    }
    [self buildStatusItem];
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"shown"]) [self.panel orderFrontRegardless];
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { [self render]; }];
    [NSTimer scheduledTimerWithTimeInterval:120 repeats:YES block:^(NSTimer *t) { [self refreshFast]; }];
    [NSTimer scheduledTimerWithTimeInterval:300 repeats:YES block:^(NSTimer *t) { [self refreshSlow]; }];
    [NSTimer scheduledTimerWithTimeInterval:600 repeats:YES block:^(NSTimer *t) { [self refreshAdmin]; }];
    [NSTimer scheduledTimerWithTimeInterval:900 repeats:YES block:^(NSTimer *t) { [self refreshSumo]; }];
    [NSTimer scheduledTimerWithTimeInterval:6 * 3600 repeats:YES block:^(NSTimer *t) { [self refreshCalendar]; }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil
        queue:nil usingBlock:^(NSNotification *note) { [self refreshAll]; }];
}

- (void)buildPanel {
    Panel *p = [[Panel alloc] initWithContentRect:NSMakeRect(0, 0, kWidth, 200)
                                        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = YES;
    p.movableByWindowBackground = YES;
    p.hidesOnDeactivate = NO;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
                           NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    p.appearance = [NSAppearance appearanceNamed:NSAppearanceNameVibrantDark];
    self.panel = p;

    self.glass = [[NSVisualEffectView alloc] initWithFrame:p.contentView.bounds];
    self.glass.material = NSVisualEffectMaterialHUDWindow;
    self.glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.glass.state = NSVisualEffectStateActive;
    self.glass.maskImage = RoundedMask(12);
    self.glass.menu = [self makeMenu];
    p.contentView = self.glass;

    NSTextField *title = [NSTextField labelWithAttributedString:[[NSAttributedString alloc] initWithString:@"SUMO SLAP DOWN"
        attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightHeavy],
                      NSForegroundColorAttributeName: NSColor.whiteColor, NSKernAttributeName: @1.6 }]];
    [self clickable:title open:@""];
    self.age = Text(@"", [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular], [NSColor colorWithWhite:1 alpha:0.45]);
    self.overall = [Dot new];
    NSStackView *head = [NSStackView new];
    [head addView:title inGravity:NSStackViewGravityLeading];
    [head addView:self.age inGravity:NSStackViewGravityTrailing];
    [head addView:self.overall inGravity:NSStackViewGravityTrailing];
    head.spacing = 6;
    head.alignment = NSLayoutAttributeCenterY;

    self.site = [Row named:@"SITE"];
    self.backend = [Row named:@"BACKEND"];
    self.sumo = [Row named:@"SUMO-API"];
    self.basho = [Row named:@"BASHO"];
    self.import = [Row named:@"IMPORT"];
    self.players = [Row named:@"PLAYERS"];
    self.teams = [Row named:@"TEAMS"];
    self.alert = Note();
    [self clickable:self.site.view open:@""];
    [self clickable:self.backend.view open:@"admin.html#conn"];
    [self clickable:self.basho.view open:@"admin.html#basho"];
    [self clickable:self.import.view open:@"admin.html#basho"];
    [self clickable:self.players.view open:@"admin.html#users"];
    [self clickable:self.teams.view open:@"fantasy.html"];

    // with the admin key: usage, PIN resets, feedback
    self.usageRule = Divider();
    self.today = [Row named:@"TODAY"];
    self.week = [Row named:@"7 DAYS"];
    self.spark = [Spark new];
    self.trend = [Row named:@"14 DAYS" with:self.spark];
    self.adminRule = Divider();
    self.resetsRow = [Row named:@"PIN RESETS"];
    self.resetLines = [Lines make];
    self.feedbackRow = [Row named:@"FEEDBACK"];
    self.feedbackLines = [Lines make];
    self.adminNote = Note();
    for (NSView *v in @[self.today.view, self.week.view, self.trend.view]) [self clickable:v open:@"admin.html#analytics"];
    for (NSView *v in @[self.resetsRow.view, self.resetLines.view]) [self clickable:v open:@"admin.html#users"];
    for (NSView *v in @[self.feedbackRow.view, self.feedbackLines.view]) [self clickable:v open:@"admin.html#feedback"];

    self.stack = [NSStackView stackViewWithViews:@[head, self.site.view, self.backend.view, self.sumo.view, self.basho.view,
                                                   self.import.view, self.players.view, self.teams.view,
                                                   self.usageRule, self.today.view, self.week.view, self.trend.view,
                                                   self.adminRule, self.resetsRow.view, self.resetLines.view,
                                                   self.feedbackRow.view, self.feedbackLines.view, self.adminNote, self.alert]];
    self.stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.stack.alignment = NSLayoutAttributeLeading;
    self.stack.spacing = 6;
    self.stack.edgeInsets = NSEdgeInsetsMake(kPad - 2, kPad, kPad, kPad);
    [self.stack setCustomSpacing:11 afterView:head];
    for (NSView *v in @[self.teams.view, self.usageRule, self.trend.view, self.adminRule, self.feedbackLines.view, self.adminNote])
        [self.stack setCustomSpacing:9 afterView:v];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.glass addSubview:self.stack];
    [NSLayoutConstraint activateConstraints:@[
        [self.stack.leadingAnchor constraintEqualToAnchor:self.glass.leadingAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.glass.topAnchor],
        [self.stack.widthAnchor constraintEqualToConstant:kWidth] ]];
    for (NSView *v in self.stack.arrangedSubviews)
        [v.widthAnchor constraintEqualToConstant:kWidth - 2 * kPad].active = YES;

    // where it was left; the first time, the top right corner of the main screen
    if (![p setFrameUsingName:@"SlapDownHUD"]) {
        NSRect vis = NSScreen.mainScreen.visibleFrame;
        [p setFrameTopLeftPoint:NSMakePoint(NSMaxX(vis) - kWidth - 24, NSMaxY(vis) - 24)];
    }
    [p setFrameAutosaveName:@"SlapDownHUD"];
    [self applyLevel];
    [self render];
}

/* A click on this part of the panel opens that page of the site. */
- (void)clickable:(NSView *)v open:(NSString *)path {
    v.identifier = path;
    [v addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(clicked:)]];
}
- (void)clicked:(NSClickGestureRecognizer *)g { [self openPath:g.view.identifier ?: @""]; }
- (void)openPath:(NSString *)path {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/%@", kSite, path]]];
}
- (void)openSite { [self openPath:@""]; }
- (void)openAdmin { [self openPath:@"admin.html"]; }

- (void)buildStatusItem {
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.item.menu = [self makeMenu];
    self.item.button.toolTip = @"Slap Down HUD";
    [self render];
}

- (NSMenu *)makeMenu {
    NSMenu *m = [NSMenu new];
    m.delegate = self;
    [m addItemWithTitle:@"Refresh now" action:@selector(refreshAll) keyEquivalent:@"r"].target = self;
    [m addItemWithTitle:@"Open Sumo Slap Down" action:@selector(openSite) keyEquivalent:@""].target = self;
    [m addItemWithTitle:@"Open the admin page" action:@selector(openAdmin) keyEquivalent:@""].target = self;
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *key = [m addItemWithTitle:@"Add admin key…" action:@selector(enterAdminKey) keyEquivalent:@""];
    key.target = self; key.tag = 3;
    NSMenuItem *forget = [m addItemWithTitle:@"Forget admin key" action:@selector(forgetAdminKey) keyEquivalent:@""];
    forget.target = self; forget.tag = 4;
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *top = [m addItemWithTitle:@"Float above windows" action:@selector(toggleTop) keyEquivalent:@""];
    top.target = self; top.tag = 1;
    NSMenuItem *shown = [m addItemWithTitle:@"Show the panel" action:@selector(toggleShown) keyEquivalent:@""];
    shown.target = self; shown.tag = 2;
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"Quit Slap Down HUD" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
    return m;
}

- (void)menuNeedsUpdate:(NSMenu *)m {
    [m itemWithTag:1].state = [NSUserDefaults.standardUserDefaults boolForKey:@"onTop"] ? NSControlStateValueOn : NSControlStateValueOff;
    [m itemWithTag:2].state = self.panel.isVisible ? NSControlStateValueOn : NSControlStateValueOff;
    [m itemWithTag:3].title = self.adminKey.length ? @"Change admin key…" : @"Add admin key…";
    [m itemWithTag:4].hidden = !self.adminKey.length;
}

/* Above every window, or down on the desktop just over the icons, under your windows. */
- (void)applyLevel {
    BOOL top = [NSUserDefaults.standardUserDefaults boolForKey:@"onTop"];
    self.panel.level = top ? NSFloatingWindowLevel : CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) + 1;
}
- (void)toggleTop {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:![d boolForKey:@"onTop"] forKey:@"onTop"];
    [self applyLevel];
}
- (void)toggleShown {
    BOOL show = !self.panel.isVisible;
    if (show) [self.panel orderFrontRegardless]; else [self.panel orderOut:nil];
    [NSUserDefaults.standardUserDefaults setBool:show forKey:@"shown"];
}

/* ---- the admin key ------------------------------------------------------------------ */

- (void)enterAdminKey {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *a = [NSAlert new];
    a.messageText = @"Admin key";
    a.informativeText = @"The key you use on the admin page. It's kept in this Mac's keychain and only ever sent to the Sumo Slap Down backend.";
    NSSecureTextField *f = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    a.accessoryView = f;
    [a addButtonWithTitle:@"Save"];
    [a addButtonWithTitle:@"Cancel"];
    a.window.initialFirstResponder = f;
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    NSString *key = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!key.length) return;
    if (!KeychainSet(@"admin-key", key)) {
        NSAlert *e = [NSAlert new];
        e.messageText = @"Couldn't save the key to the keychain.";
        [e runModal];
        return;
    }
    self.adminKey = key;
    self.adminState = AdminChecking;
    self.adminError = nil;
    self.stats = nil; self.resets = nil; self.feedback = nil;
    [self refreshAdmin];
}

- (void)forgetAdminKey {
    KeychainSet(@"admin-key", nil);
    self.adminKey = nil;
    self.adminState = AdminNone;
    self.stats = nil; self.resets = nil; self.feedback = nil;
    [self render];
}

/* ---- checks ------------------------------------------------------------------------- */

- (void)send:(NSMutableURLRequest *)rq done:(void (^)(NSInteger code, NSData *body, double ms))done {
    [rq setValue:@"SlapDownHUD/1.1 (+https://sumoslapdown.com)" forHTTPHeaderField:@"User-Agent"];
    self.pending++;
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    [[self.http dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        double ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000;
        NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            done(code, d, ms);
            self.pending--;
            [self render];
            if (self.snapshot && self.pending == 0) [self finishSnapshot];
        });
    }] resume];
}

- (void)fetch:(NSString *)url method:(NSString *)method done:(void (^)(NSInteger code, NSData *body, double ms))done {
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    rq.HTTPMethod = method;
    [self send:rq done:done];
}

/* An admin read, the way admin.html makes it: POST, key in the body, never the URL. */
- (void)admin:(NSString *)action done:(void (^)(NSDictionary *reply))done {
    NSString *key = self.adminKey;
    if (!key.length || self.adminState == AdminRefused) return;
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:self.api]];
    rq.HTTPMethod = @"POST";
    [rq setValue:@"text/plain;charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{ @"action": action, @"adminKey": key } options:0 error:nil];
    [self send:rq done:^(NSInteger code, NSData *b, double ms) {
        if (![key isEqualToString:self.adminKey ?: @""]) return;          // the key changed while this was out
        NSDictionary *j = JSON(b);
        if ([j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue]) {
            self.adminState = AdminOK;
            self.adminError = nil;
            done(j);
            return;
        }
        NSString *err = [j isKindOfClass:NSDictionary.class] ? Str(j[@"error"]) : @"";
        if ([err isEqualToString:@"Not authorised."]) self.adminState = AdminRefused;           // stop asking
        else if ([err hasPrefix:@"Too many attempts"]) {
            self.adminState = AdminLocked;
            self.adminRetryAt = [NSDate dateWithTimeIntervalSinceNow:6 * 60];
        } else self.adminError = err.length ? err : code ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : @"No answer";
    }];
}

- (void)refreshAll { [self refreshFast]; [self refreshSlow]; [self refreshCalendar]; [self refreshAdmin]; }

- (void)refreshFast {
    [self fetch:[kSite stringByAppendingString:@"/"] method:@"HEAD" done:^(NSInteger code, NSData *b, double ms) {
        BOOL up = code >= 200 && code < 400;
        self.siteLevel = up ? (ms > 3000 ? LWarn : LGood) : LBad;
        self.siteText = up ? [NSString stringWithFormat:@"Up · %.0f ms", ms]
                           : code ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : @"No answer";
    }];
    [self fetch:[self.api stringByAppendingString:@"?action=whatsNew"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code == 200 && [j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue]) {
            self.news = j;
            self.apiLevel = ms > 4000 ? LWarn : LGood;
            self.apiMs = ms;
        } else {
            self.apiLevel = LBad;
            self.apiText = code ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : @"No answer";
        }
        self.checked = NSDate.date;
    }];
}

- (void)refreshSlow {
    [self fetch:[self.api stringByAppendingString:@"?action=__health"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code == 200 && [j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue]) self.health = j;
    }];
    [self fetch:[self.api stringByAppendingString:@"?action=list"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code == 200 && [j isKindOfClass:NSDictionary.class] && [j[@"users"] isKindOfClass:NSArray.class]) self.users = j[@"users"];
    }];
}

/* PIN resets first: a single call proves the key before anything else is asked.
   Then feedback, and the usage numbers when they're 20 minutes old. */
- (void)refreshAdmin {
    if (!self.adminKey.length || self.adminState == AdminRefused) return;
    if (self.adminState == AdminLocked && [NSDate.date compare:self.adminRetryAt] == NSOrderedAscending) return;
    [self admin:@"adminPinResets" done:^(NSDictionary *j) {
        self.resets = [j[@"resets"] isKindOfClass:NSArray.class] ? j[@"resets"] : @[];
        [self admin:@"adminFeedback" done:^(NSDictionary *f) {
            self.feedback = [f[@"feedback"] isKindOfClass:NSArray.class] ? f[@"feedback"] : @[];
        }];
        if (!self.statsAt || [NSDate.date timeIntervalSinceDate:self.statsAt] > 19 * 60)
            [self admin:@"adminStats" done:^(NSDictionary *s) { self.stats = s; self.statsAt = NSDate.date; }];
    }];
}

/* The site's own calendar: banzuke day, day 1 (the lock) and day 15 of each basho. */
- (void)refreshCalendar {
    [self fetch:[kSite stringByAppendingString:@"/gg-basho.js"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSString *js = code == 200 && b ? [[NSString alloc] initWithData:b encoding:NSUTF8StringEncoding] : nil;
        if (js) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
                @"name:\"([^\"]+)\",\\s*venue:\"[^\"]*\",\\s*banzuke:\"([^\"]+)\",\\s*start:\"([^\"]+)\",\\s*end:\"([^\"]+)\""
                options:0 error:nil];
            NSMutableArray *cal = [NSMutableArray array];
            for (NSTextCheckingResult *m in [re matchesInString:js options:0 range:NSMakeRange(0, js.length)]) {
                Basho *x = [Basho new];
                x.name = [js substringWithRange:[m rangeAtIndex:1]];
                x.banzuke = ISO([js substringWithRange:[m rangeAtIndex:2]]);
                x.start = ISO([js substringWithRange:[m rangeAtIndex:3]]);
                x.end = ISO([js substringWithRange:[m rangeAtIndex:4]]);
                if (x.banzuke && x.start && x.end) [cal addObject:x];
            }
            [cal sortUsingComparator:^NSComparisonResult(Basho *p, Basho *q) { return [p.start compare:q.start]; }];
            if (cal.count) self.calendar = cal;
        }
        [self refreshSumo];
    }];
}

/* The basho being fought, or the next one. */
- (Basho *)currentBasho {
    NSDate *now = NSDate.date;
    for (Basho *b in self.calendar) if ([b.end compare:now] == NSOrderedDescending) return b;
    return nil;
}

- (void)refreshSumo {
    Basho *cur = [self currentBasho];
    if (!cur) return;
    NSCalendar *jst = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    jst.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Tokyo"];
    NSDateComponents *k = [jst components:NSCalendarUnitYear | NSCalendarUnitMonth fromDate:cur.start];
    NSString *url = [NSString stringWithFormat:@"https://sumo-api.com/api/basho/%04ld%02ld/banzuke/Makuuchi", (long)k.year, (long)k.month];
    NSString *short_ = First(cur.name);
    [self fetch:url method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code != 200 || ![j isKindOfClass:NSDictionary.class]) {
            self.sumoLevel = LBad;
            self.sumoText = code ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : @"No answer";
            return;
        }
        NSUInteger n = ([j[@"east"] isKindOfClass:NSArray.class] ? [j[@"east"] count] : 0) +
                       ([j[@"west"] isKindOfClass:NSArray.class] ? [j[@"west"] count] : 0);
        BOOL due = [NSDate.date compare:cur.banzuke] != NSOrderedAscending;
        self.sumoLevel = n >= 40 || !due ? LGood : LWarn;
        self.sumoText = n >= 40 ? [NSString stringWithFormat:@"Up · %@ banzuke posted", short_]
                      : due ? [NSString stringWithFormat:@"Up · no %@ banzuke yet", short_]
                            : [NSString stringWithFormat:@"Up · %@ banzuke not out yet", short_];
    }];
}

/* ---- drawing it all ----------------------------------------------------------------- */

- (void)render {
    NSDate *now = NSDate.date;
    __block Level worst = LUnknown;
    __block Level alertLevel = LUnknown;
    NSMutableArray<NSString *> *alerts = [NSMutableArray array];
    void (^flag)(NSString *, Level) = ^(NSString *msg, Level l) { [alerts addObject:msg]; alertLevel = MAX(alertLevel, l); };
    void (^row)(Row *, NSString *, Level) = ^(Row *r, NSString *text, Level l) { [r set:text level:l]; worst = MAX(worst, l); };

    // site and backend
    row(self.site, self.siteText ?: @"…", self.siteLevel);
    if (self.siteLevel == LBad) flag(@"sumoslapdown.com isn't answering.", LBad);
    if (self.apiLevel == LBad) {
        row(self.backend, self.apiText ?: @"No answer", LBad);
        flag(@"The backend isn't answering: nobody can log in or save a team.", LBad);
    } else if (self.apiLevel != LUnknown) {
        NSString *v = Str(self.health[@"backend"]);
        if (v.length > 11 && [v characterAtIndex:4] == '-') v = [v substringFromIndex:5];   // 2026-10-23-x → 10-23-x
        BOOL maint = [self.health[@"maintenance"] boolValue], live = !self.health || [self.health[@"live"] boolValue];
        row(self.backend, [NSString stringWithFormat:@"%@%@%.0f ms", v, v.length ? @" · " : @"", self.apiMs],
            maint || !live ? LWarn : self.apiLevel);
        if (maint) flag(@"The backend is in maintenance mode.", LWarn);
        if (!live) flag(@"Supabase isn't live: pages are on the Apps Script backend.", LWarn);
    } else row(self.backend, @"…", LUnknown);
    row(self.sumo, self.sumoText ?: @"…", self.sumoLevel);
    if (self.sumoLevel == LBad) flag(@"sumo-api isn't answering: pages fall back to their bundled ranks.", LWarn);

    // the basho and its clock
    Basho *cur = [self currentBasho];
    NSString *onSite = Str(self.news[@"basho"]);
    NSString *menuText = @"SSD";
    BOOL fighting = cur && [now compare:cur.start] != NSOrderedAscending;
    NSTimeInterval toLock = cur ? [cur.start timeIntervalSinceDate:now] : 0;
    if (!cur || !self.news) row(self.basho, onSite.length ? onSite : @"…", LUnknown);
    else if (fighting) {
        NSInteger day = MIN(15, (NSInteger)([now timeIntervalSinceDate:cur.start] / 86400) + 1);
        BOOL rolled = [onSite isEqualToString:cur.name];
        row(self.basho, [NSString stringWithFormat:@"%@ · day %ld", cur.name, (long)day], rolled ? LGood : LBad);
        if (!rolled) flag([NSString stringWithFormat:@"%@ has begun, but the site is still on %@.", cur.name, onSite], LBad);
        menuText = [NSString stringWithFormat:@"Day %ld", (long)day];
    } else if ([now compare:cur.banzuke] == NSOrderedAscending) {
        row(self.basho, [NSString stringWithFormat:@"%@ banzuke in %@", First(cur.name), Span([cur.banzuke timeIntervalSinceDate:now])], LGood);
    } else {
        BOOL rolled = [onSite isEqualToString:cur.name];
        row(self.basho, [NSString stringWithFormat:@"%@ · lock in %@", First(cur.name), Span(toLock)], rolled ? LGood : LWarn);
        if (!rolled) flag([NSString stringWithFormat:@"The %@ banzuke is out, but the site is still on %@. Fill in the %@ league records, then start %@ on the admin page.",
                           First(cur.name), onSite, onSite, cur.name],
                          toLock < 2 * 86400 ? LBad : LWarn);
        menuText = Span(toLock);
        if (menuText.length > 7) menuText = [menuText substringToIndex:[menuText rangeOfString:@"h"].location + 1];
    }

    // the hourly results import (pg_cron, :07 past every hour)
    NSDate *imp = ISO(self.news[@"lastImport"]);
    if (!imp) row(self.import, @"…", LUnknown);
    else {
        NSTimeInterval a = [now timeIntervalSinceDate:imp];
        Level l = a < 75 * 60 ? LGood : (fighting && a > 3 * 3600 ? LBad : LWarn);
        row(self.import, [NSString stringWithFormat:@"%@ · %@", [self.clock stringFromDate:imp], Ago(a)], l);
        if (l != LGood) flag([NSString stringWithFormat:@"The hourly import last ran %@: its job may have stopped.", Ago(a)], l);
    }

    // players and their teams
    if (!self.users) { row(self.players, @"…", LUnknown); row(self.teams, @"…", LUnknown); }
    else {
        NSInteger teams = 0, full = 0, today = 0;
        for (NSDictionary *u in self.users) {
            if (![u isKindOfClass:NSDictionary.class]) continue;
            NSDate *saved = ISO(u[@"updated"]);
            if (saved && [now timeIntervalSinceDate:saved] < 86400) today++;
            NSDictionary *t = [u[@"team"] isKindOfClass:NSDictionary.class] ? u[@"team"] : nil;
            if (!t.count) continue;
            teams++;
            NSInteger picks = 0;
            for (id v in t.allValues) if ([v isKindOfClass:NSString.class] && [v length]) picks++;
            if (picks >= 7) full++;
        }
        NSString *saves = today == 0 ? @"no team saves today" : today == 1 ? @"1 team saved today"
                        : [NSString stringWithFormat:@"%ld teams saved today", (long)today];
        row(self.players, [NSString stringWithFormat:@"%ld · %@", (long)self.users.count, saves], LGood);
        BOOL gaps = full < teams, soon = cur && !fighting && toLock > 0 && toLock < 86400;
        row(self.teams, [NSString stringWithFormat:@"%ld saved · %ld full", (long)teams, (long)full], gaps && soon ? LWarn : LGood);
        if (gaps && soon) flag([NSString stringWithFormat:@"%ld teams still have empty slots, and teams lock in %@.", (long)(teams - full), Span(toLock)], LWarn);
    }

    // with the admin key: usage, PIN resets, feedback
    NSMutableArray<NSString *> *todo = [NSMutableArray array];
    BOOL ok = self.adminState == AdminOK;
    BOOL showUsage = ok && self.stats, showAdmin = ok && self.resets;
    for (NSView *v in @[self.usageRule, self.today.view, self.week.view, self.trend.view]) v.hidden = !showUsage;
    for (NSView *v in @[self.adminRule, self.resetsRow.view, self.feedbackRow.view]) v.hidden = !showAdmin;
    if (showUsage) {
        NSDictionary *pv = [self.stats[@"pageviews"] isKindOfClass:NSDictionary.class] ? self.stats[@"pageviews"] : @{};
        NSArray *days = [pv[@"byDay"] isKindOfClass:NSArray.class] ? pv[@"byDay"] : @[];
        NSDictionary *d = [days.lastObject isKindOfClass:NSDictionary.class] ? days.lastObject : @{};
        row(self.today, [NSString stringWithFormat:@"%@ views · %@ visitors", Num(d[@"total"]), Num(d[@"unique"])], LGood);
        row(self.week, [NSString stringWithFormat:@"%@ views · %@ visitors", Num(pv[@"last7Total"]), Num(pv[@"last7Unique"])], LGood);
        NSMutableArray *v = [NSMutableArray array];
        NSInteger peak = 0;
        for (NSDictionary *x in days) if ([x isKindOfClass:NSDictionary.class]) {
            [v addObject:@([x[@"unique"] integerValue])];
            peak = MAX(peak, [x[@"unique"] integerValue]);
        }
        self.spark.values = v;
        row(self.trend, [NSString stringWithFormat:@"peak %ld", (long)peak], LGood);
        self.trend.view.toolTip = @"Visitors a day for the last 14 days (UTC days; today is the green bar)";
        self.today.view.toolTip = @"Today as a UTC day, which starts at 7 or 8 PM Eastern";
    }
    if (showAdmin) {
        NSMutableArray *who = [NSMutableArray array];
        for (NSDictionary *r in self.resets) {
            if (![r isKindOfClass:NSDictionary.class]) continue;
            NSDate *at = ISO(r[@"requested"]);
            NSString *name = Str(r[@"name"]);
            [who addObject:[NSString stringWithFormat:@"%@%@%@", Str(r[@"handle"]),
                            name.length ? [NSString stringWithFormat:@" (%@)", name] : @"",
                            at ? [@" · " stringByAppendingString:Ago([now timeIntervalSinceDate:at])] : @""]];
        }
        row(self.resetsRow, who.count ? [NSString stringWithFormat:@"%ld waiting", (long)who.count] : @"None waiting", who.count ? LWarn : LGood);
        [self.resetLines set:[who subarrayWithRange:NSMakeRange(0, MIN(3, who.count))]];
        if (who.count) [todo addObject:[NSString stringWithFormat:@"%ld PIN reset%@", (long)who.count, who.count == 1 ? @"" : @"s"]];

        NSMutableArray *said = [NSMutableArray array];
        NSInteger fresh = 0, all = 0;
        for (NSDictionary *f in self.feedback ?: @[]) {
            if (![f isKindOfClass:NSDictionary.class]) continue;
            all++;
            if (![Str(f[@"status"]) isEqualToString:@"new"]) continue;
            fresh++;
            if (said.count >= 2) continue;
            NSDate *at = ISO(f[@"created"]);
            NSString *what = Str(f[@"subject"]).length ? Str(f[@"subject"]) : Str(f[@"message"]);
            what = [[what componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
            [said addObject:[NSString stringWithFormat:@"%@%@ from %@: %@", at ? [Ago([now timeIntervalSinceDate:at]) stringByAppendingString:@" · "] : @"",
                             Str(f[@"kind"]), Str(f[@"handle"]).length ? Str(f[@"handle"]) : @"anonymous", what]];
        }
        if (self.feedback) row(self.feedbackRow, fresh ? [NSString stringWithFormat:@"%ld new · %ld in all", (long)fresh, (long)all]
                                                       : [NSString stringWithFormat:@"Nothing new · %ld in all", (long)all], fresh ? LWarn : LGood);
        else row(self.feedbackRow, @"…", LUnknown);
        [self.feedbackLines set:said];
        if (fresh) [todo addObject:[NSString stringWithFormat:@"%ld new feedback", (long)fresh]];
    } else {
        [self.resetLines set:@[]];
        [self.feedbackLines set:@[]];
    }

    NSString *note = @"";
    Level noteLevel = LUnknown;
    switch (self.adminState) {
        case AdminNone:     note = @"Add the admin key from the menu to see site usage, PIN resets and feedback."; break;
        case AdminChecking: note = @"Checking the admin key…"; break;
        case AdminRefused:  note = @"The admin key was refused, so the HUD has stopped asking. Enter it again from the menu.";
                            noteLevel = LWarn; break;
        case AdminLocked:   note = [NSString stringWithFormat:@"Admin is locked for a few minutes after too many wrong keys. Trying again at %@.",
                                    [self.clock stringFromDate:self.adminRetryAt]];
                            noteLevel = LWarn; break;
        case AdminOK:       if (self.adminError) { note = [@"Admin read failed: " stringByAppendingString:self.adminError]; noteLevel = LWarn; } break;
    }
    if (![self.adminNote.stringValue isEqualToString:note]) self.adminNote.stringValue = note;
    self.adminNote.textColor = noteLevel == LUnknown ? [NSColor colorWithWhite:1 alpha:0.5] : Tint(noteLevel);
    self.adminNote.hidden = note.length == 0;
    worst = MAX(worst, noteLevel);

    // header, alert, menu bar
    Level overall = MAX(worst, alertLevel);
    self.overall.level = overall;
    self.age.stringValue = self.checked ? [NSString stringWithFormat:@"checked %@", Ago([now timeIntervalSinceDate:self.checked])] : @"";
    NSString *text = [alerts componentsJoinedByString:@"\n"];
    if (![self.alert.stringValue isEqualToString:text]) self.alert.stringValue = text;
    self.alert.textColor = Tint(alertLevel);
    if (self.alert.hidden != (alerts.count == 0)) self.alert.hidden = alerts.count == 0;
    [self fit];

    if (self.item) {
        NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:@"● "
            attributes:@{ NSForegroundColorAttributeName: Tint(overall), NSFontAttributeName: [NSFont systemFontOfSize:12] }];
        [t appendAttributedString:[[NSAttributedString alloc] initWithString:menuText
            attributes:@{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular] }]];
        if (![self.item.button.attributedTitle isEqualToAttributedString:t]) self.item.button.attributedTitle = t;
        NSMutableArray *tip = [alerts mutableCopy];
        if (todo.count) [tip addObject:[todo componentsJoinedByString:@" · "]];
        self.item.button.toolTip = tip.count ? [tip componentsJoinedByString:@"\n"] : @"Slap Down HUD: all good";
    }
}

/* Size the panel to its rows, keeping its top edge where it is. */
- (void)fit {
    [self.stack layoutSubtreeIfNeeded];
    CGFloat h = ceil(self.stack.fittingSize.height);
    NSRect f = self.panel.frame;
    if (fabs(f.size.height - h) < 0.5 && f.size.width == kWidth) return;
    [self.panel setFrame:NSMakeRect(f.origin.x, NSMaxY(f) - h, kWidth, h) display:YES];
    [self.panel invalidateShadow];
}

- (void)finishSnapshot {
    if (!self.snapshot) return;
    [self render];
    NSView *v = self.glass;
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:self.snapshot atomically:YES];
    self.snapshot = nil;
    [NSApp terminate:nil];
}

@end

/* Store, read back and delete a throwaway item: proves the keychain calls work
   without going near the real admin key. */
static int KeychainSelfTest(void) {
    NSString *probe = [NSUUID UUID].UUIDString;
    BOOL set = KeychainSet(@"selftest", probe);
    BOOL same = [KeychainGet(@"selftest") isEqualToString:probe];
    KeychainSet(@"selftest", nil);
    BOOL gone = KeychainGet(@"selftest") == nil;
    printf("keychain: store %s, read back %s, delete %s\n", set ? "ok" : "FAILED", same ? "ok" : "FAILED", gone ? "ok" : "FAILED");
    return set && same && gone ? 0 : 1;
}

/* The HUD shows no menu bar, but AppKit still looks for ⌘X, ⌘C, ⌘V and ⌘A in
   the main menu's Edit items; without them the admin key dialog can't be
   pasted into. */
static NSMenu *EditMenu(void) {
    NSMenu *bar = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""].submenu = edit;
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    return bar;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        if ([args containsObject:@"--keychain-selftest"]) return KeychainSelfTest();
        NSApplication *app = NSApplication.sharedApplication;
        App *delegate = [App new];
        NSString *(^arg)(NSString *) = ^NSString *(NSString *flag) {
            NSUInteger i = [args indexOfObject:flag];
            return i != NSNotFound && i + 1 < args.count ? args[i + 1] : nil;
        };
        delegate.snapshot = arg(@"--snapshot");
        if (delegate.snapshot) {            // test hooks, for a stand-in backend only
            delegate.api = arg(@"--api");
            delegate.adminKey = arg(@"--admin-key");
        }
        app.delegate = delegate;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        app.mainMenu = EditMenu();
        [app run];
    }
    return 0;
}
