// Slap Down HUD: a small glass panel on the desktop that keeps an eye on
// sumoslapdown.com. The site, the backend, sumo-api, the basho and its clock,
// the hourly results import, and the players' teams, with a menu bar dot that
// goes amber or red when something needs Sean.
//
// Built by hud/build.sh with the Command Line Tools' clang (this Mac's swiftc
// can't import Foundation). It reads public endpoints only, and gently, for the
// Supabase free plan's 500K calls a month: whatsNew and the site every 2
// minutes, the backend's health and the player list every 5, sumo-api every 15,
// the basho calendar (gg-basho.js) every 6 hours. About 40K calls a month.
//
//   SlapDownHUD --snapshot out.png   load everything once, draw the panel to a
//                                    PNG and quit (for checking a change)

#import <Cocoa/Cocoa.h>

static NSString *const kSite = @"https://sumoslapdown.com";
static NSString *const kAPI = @"https://ulzbcqnvltbioajvgvrr.supabase.co/functions/v1/api";
static const CGFloat kWidth = 312, kPad = 14;

typedef NS_ENUM(NSInteger, Level) { LUnknown, LGood, LWarn, LBad };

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

/* "Kyushu" from "Kyushu 2026" */
static NSString *First(NSString *name) { return [name componentsSeparatedByString:@" "].firstObject ?: name; }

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

static NSTextField *Text(NSString *s, NSFont *font, NSColor *color) {
    NSTextField *t = [NSTextField labelWithString:s];
    t.font = font;
    t.textColor = color;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    [t setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                forOrientation:NSLayoutConstraintOrientationHorizontal];
    return t;
}

@interface Row : NSObject
@property (strong) NSStackView *view;
@property (strong) Dot *dot;
@property (strong) NSTextField *value;
@end
@implementation Row
+ (instancetype)named:(NSString *)name {
    Row *r = [Row new];
    r.dot = [Dot new];
    NSTextField *k = Text(name, [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold], [NSColor colorWithWhite:1 alpha:0.5]);
    [k.widthAnchor constraintEqualToConstant:64].active = YES;
    r.value = Text(@"…", [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], [NSColor colorWithWhite:1 alpha:0.92]);
    r.view = [NSStackView stackViewWithViews:@[r.dot, k, r.value]];
    r.view.spacing = 8;
    r.view.alignment = NSLayoutAttributeCenterY;
    return r;
}
- (void)set:(NSString *)text level:(Level)level {
    if (![self.value.stringValue isEqualToString:text]) self.value.stringValue = text;
    if (self.dot.level != level) self.dot.level = level;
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
@property (strong) NSTextField *age, *alert;
@property (strong) Row *site, *backend, *sumo, *basho, *import, *players, *teams;
@property (strong) NSURLSession *http;
@property (strong) NSDateFormatter *clock;
@property (copy) NSString *snapshot;
@property (nonatomic) NSInteger pending;
// what the last checks found
@property (strong) NSDictionary *news, *health;
@property (strong) NSArray<NSDictionary *> *users;
@property (strong) NSArray<Basho *> *calendar;
@property (nonatomic) Level siteLevel, apiLevel, sumoLevel;
@property (nonatomic) double apiMs;
@property (copy) NSString *siteText, *apiText, *sumoText;
@property (strong) NSDate *checked;
@end

@implementation App

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = 20;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    self.http = [NSURLSession sessionWithConfiguration:c];
    self.clock = [NSDateFormatter new];
    self.clock.dateFormat = @"h:mm a";
    [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"onTop": @YES, @"shown": @YES }];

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
    NSClickGestureRecognizer *twice = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(openSite)];
    twice.numberOfClicksRequired = 2;
    [self.glass addGestureRecognizer:twice];
    p.contentView = self.glass;

    NSTextField *title = [NSTextField labelWithAttributedString:[[NSAttributedString alloc] initWithString:@"SUMO SLAP DOWN"
        attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightHeavy],
                      NSForegroundColorAttributeName: NSColor.whiteColor, NSKernAttributeName: @1.6 }]];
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
    self.alert = [NSTextField wrappingLabelWithString:@""];
    self.alert.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.alert.preferredMaxLayoutWidth = kWidth - 2 * kPad;
    self.alert.hidden = YES;

    self.stack = [NSStackView stackViewWithViews:@[head, self.site.view, self.backend.view, self.sumo.view, self.basho.view,
                                                   self.import.view, self.players.view, self.teams.view, self.alert]];
    self.stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.stack.alignment = NSLayoutAttributeLeading;
    self.stack.spacing = 6;
    self.stack.edgeInsets = NSEdgeInsetsMake(kPad - 2, kPad, kPad, kPad);
    [self.stack setCustomSpacing:11 afterView:head];
    [self.stack setCustomSpacing:10 afterView:self.teams.view];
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
}

- (void)openSite { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:kSite]]; }
- (void)openAdmin { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[kSite stringByAppendingString:@"/admin.html"]]]; }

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

/* ---- checks ------------------------------------------------------------------------- */

- (void)fetch:(NSString *)url method:(NSString *)method done:(void (^)(NSInteger code, NSData *body, double ms))done {
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    rq.HTTPMethod = method;
    [rq setValue:@"SlapDownHUD/1.0 (+https://sumoslapdown.com)" forHTTPHeaderField:@"User-Agent"];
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

- (void)refreshAll { [self refreshFast]; [self refreshSlow]; [self refreshCalendar]; }

- (void)refreshFast {
    [self fetch:[kSite stringByAppendingString:@"/"] method:@"HEAD" done:^(NSInteger code, NSData *b, double ms) {
        BOOL up = code >= 200 && code < 400;
        self.siteLevel = up ? (ms > 3000 ? LWarn : LGood) : LBad;
        self.siteText = up ? [NSString stringWithFormat:@"Up · %.0f ms", ms]
                           : code ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : @"No answer";
    }];
    [self fetch:[kAPI stringByAppendingString:@"?action=whatsNew"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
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
    [self fetch:[kAPI stringByAppendingString:@"?action=__health"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code == 200 && [j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue]) self.health = j;
    }];
    [self fetch:[kAPI stringByAppendingString:@"?action=list"] method:@"GET" done:^(NSInteger code, NSData *b, double ms) {
        NSDictionary *j = JSON(b);
        if (code == 200 && [j isKindOfClass:NSDictionary.class] && [j[@"users"] isKindOfClass:NSArray.class]) self.users = j[@"users"];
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
        NSString *v = self.health[@"backend"] ?: @"";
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
    NSString *onSite = self.news[@"basho"] ?: @"";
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
        self.item.button.toolTip = alerts.count ? text : @"Slap Down HUD: all good";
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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        App *delegate = [App new];
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        NSUInteger i = [args indexOfObject:@"--snapshot"];
        if (i != NSNotFound && i + 1 < args.count) delegate.snapshot = args[i + 1];
        app.delegate = delegate;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        [app run];
    }
    return 0;
}
