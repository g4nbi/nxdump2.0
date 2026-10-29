// NXDump 0.2 - passive diagnostic tweak (ElleKit/TweakInject).
// Nyxian runs its own SpringBoard. This inspects the dock / icon list / layout objects
// (getter values + class members), copies the report to the clipboard and saves nxdump.txt.
// It does not modify anything.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

static NSMutableString *O;
static BOOL gDone = NO;
static int gLines = 0;
static NSString *gLock = nil;

static void L(NSString *f, ...) NS_FORMAT_FUNCTION(1, 2);
static void L(NSString *f, ...) {
    va_list a; va_start(a, f);
    NSString *s = [[NSString alloc] initWithFormat:f arguments:a];
    va_end(a);
    [O appendString:s]; [O appendString:@"\n"];
}

static NSString *ind(int d) {
    return [@"" stringByPaddingToLength:(NSUInteger)(d * 2) withString:@" " startingAtIndex:0];
}

static BOOL isSBName(const char *n) { return n && (strncmp(n, "SB", 2) == 0 || strncmp(n, "NX", 2) == 0); }
static BOOL isSB(id o) { return o && isSBName(class_getName(object_getClass(o))); }

static NSArray *goodWords(void) {
    return @[@"column", @"row", @"max", @"number", @"layout", @"spacing", @"inset", @"capacity", @"count", @"full",
             @"grid", @"orientation", @"location", @"icons", @"model", @"dock", @"size", @"pitch", @"offset",
             @"width", @"height", @"page", @"configuration", @"provider", @"scroll", @"paging"];
}
static BOOL hasGood(NSString *s) {
    NSString *l = s.lowercaseString;
    for (NSString *g in goodWords()) if ([l containsString:g]) return YES;
    return NO;
}
static BOOL getterNameOK(const char *sn) {
    NSString *s = @(sn);
    if ([s containsString:@":"] || [s hasPrefix:@"_"] || [s hasPrefix:@"."]) return NO;
    for (NSString *b in @[@"set", @"init", @"add", @"remove", @"reload", @"update", @"did", @"will", @"should", @"handle",
                          @"perform", @"load", @"save", @"delete", @"prepare", @"dismiss", @"present", @"begin", @"end",
                          @"reset", @"clear", @"invalidate", @"become", @"resign", @"draw", @"layoutSubviews",
                          @"layoutIfNeeded", @"dealloc", @"retain", @"release", @"autorelease", @"copy", @"mutableCopy",
                          @"new", @"encode", @"snapshot", @"animate", @"enumerate", @"create", @"make", @"build",
                          @"configure", @"apply", @"insert", @"move", @"pop", @"push", @"show", @"hide", @"start",
                          @"stop", @"toggle", @"fire", @"scrollTo", @"purge", @"cancel"])
        if ([s hasPrefix:b]) return NO;
    return hasGood(s);
}

static NSString *hexOf(const void *b, NSUInteger n) {
    NSMutableString *s = [NSMutableString string];
    const unsigned char *p = b;
    for (NSUInteger i = 0; i < n; i++) [s appendFormat:@"%02x", p[i]];
    return s;
}

static NSString *callGetter(id obj, SEL sel) {
    @try {
        NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != 2) return nil;
        const char *rt = sig.methodReturnType;
        if (rt[0] == 'v') return nil;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = obj; inv.selector = sel;
        [inv invoke];
        switch (rt[0]) {
            case 'B': { BOOL v = NO; [inv getReturnValue:&v]; return v ? @"YES" : @"NO"; }
            case 'c': { char v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%d", v]; }
            case 'i': { int v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%d", v]; }
            case 'I': { unsigned v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%u", v]; }
            case 'q': { long long v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%lld", v]; }
            case 'Q': { unsigned long long v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%llu", v]; }
            case 'd': { double v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%g", v]; }
            case 'f': { float v = 0; [inv getReturnValue:&v]; return [NSString stringWithFormat:@"%g", v]; }
            case '@': {
                __unsafe_unretained id v = nil;
                [inv getReturnValue:&v];
                if (!v) return @"nil";
                NSMutableString *s = [NSMutableString stringWithString:NSStringFromClass([v class])];
                if ([v isKindOfClass:NSArray.class]) [s appendFormat:@" count=%lu", (unsigned long)[(NSArray *)v count]];
                else if ([v isKindOfClass:NSString.class]) [s appendFormat:@" '%@'", v];
                else if ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSValue.class]) [s appendFormat:@" %@", v];
                return s;
            }
            case '{': {
                NSUInteger len = 0;
                NSGetSizeAndAlignment(rt, &len, NULL);
                if (len == 0 || len > 64) return nil;
                void *buf = calloc(1, len);
                [inv getReturnValue:buf];
                NSString *r;
                if (strncmp(rt, "{CGSize", 7) == 0) r = NSStringFromCGSize(*(CGSize *)buf);
                else if (strncmp(rt, "{CGPoint", 8) == 0) r = NSStringFromCGPoint(*(CGPoint *)buf);
                else if (strncmp(rt, "{CGRect", 7) == 0) r = NSStringFromCGRect(*(CGRect *)buf);
                else if (strncmp(rt, "{UIEdgeInsets", 13) == 0) r = NSStringFromUIEdgeInsets(*(UIEdgeInsets *)buf);
                else r = [NSString stringWithFormat:@"%s hex=%@", rt, hexOf(buf, len)];
                free(buf);
                return r;
            }
            default: return nil;
        }
    } @catch (id e) { return nil; }
}

static id getObj(id o, NSString *sel) {
    SEL s = NSSelectorFromString(sel);
    if (![o respondsToSelector:s]) return nil;
    NSMethodSignature *sg = [o methodSignatureForSelector:s];
    if (!sg || sg.numberOfArguments != 2 || sg.methodReturnType[0] != '@') return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(o, s); } @catch (id e) { return nil; }
}

static void addObj(NSMutableArray *objs, NSMutableArray *labels, id o, NSString *label) {
    if (!o) return;
    for (id x in objs) if (x == o) return;
    [objs addObject:o]; [labels addObject:label];
}

static void dumpFiltered(Class c) {
    Class sup = class_getSuperclass(c);
    L(@"\nCLASS %s : %s", class_getName(c), sup ? class_getName(sup) : "-");
    unsigned n = 0;
    Ivar *iv = class_copyIvarList(c, &n);
    for (unsigned j = 0; j < n && j < 60; j++) {
        const char *nm = ivar_getName(iv[j]); const char *ty = ivar_getTypeEncoding(iv[j]);
        L(@"  ivar %s  %s", nm ? nm : "?", ty ? ty : "?");
    }
    free(iv);
    Method *ms = class_copyMethodList(c, &n);
    int printed = 0;
    for (unsigned j = 0; j < n && printed < 140; j++) {
        const char *sn = sel_getName(method_getName(ms[j]));
        if (n > 40 && !hasGood(@(sn))) continue;
        L(@"  - %s", sn); printed++;
    }
    if (n > 40) L(@"  (%u instance methods total, filtered)", n);
    free(ms);
    ms = class_copyMethodList(object_getClass(c), &n);
    for (unsigned j = 0; j < n && j < 30; j++) L(@"  + %s", sel_getName(method_getName(ms[j])));
    free(ms);
}

static void viewTree(UIView *v, int d, int maxd) {
    if (gLines++ > 400) return;
    NSMutableString *x = [NSMutableString stringWithFormat:@"%@%@ %@", ind(d), NSStringFromClass(v.class), NSStringFromCGRect(v.frame)];
    if (v.hidden) [x appendString:@" hidden"];
    if ([v isKindOfClass:UIScrollView.class]) {
        UIScrollView *sv = (UIScrollView *)v;
        [x appendFormat:@" SCROLL content=%@ paging=%d", NSStringFromCGSize(sv.contentSize), sv.pagingEnabled];
    }
    L(@"%@", x);
    if (d >= maxd) return;
    for (UIView *s in v.subviews) viewTree(s, d + 1, maxd);
}

static void walkVC(UIViewController *vc, int d, NSMutableArray *homes) {
    if (!vc || d > 14) return;
    if ([NSStringFromClass(vc.class) rangeOfString:@"HomeScreen"].location != NSNotFound) [homes addObject:vc];
    for (UIViewController *c in vc.childViewControllers) walkVC(c, d + 1, homes);
    UIViewController *p = vc.presentedViewController;
    if (p && p.presentingViewController == vc) walkVC(p, d + 1, homes);
}

static NSArray *allWindows(void) {
    NSMutableArray *a = [NSMutableArray array];
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *s in app.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class]) [a addObjectsFromArray:((UIWindowScene *)s).windows];
    if (!a.count && app.windows) [a addObjectsFromArray:app.windows];
    return a;
}

static void findViews(UIView *v, NSMutableDictionary *out, int d) {
    if (d > 16) return;
    NSString *n = NSStringFromClass(v.class);
    for (NSString *k in @[@"SBDockView", @"SBDockIconListView", @"SBRootFolderView", @"SBIconScrollView", @"SBIconListView"])
        if ([n isEqualToString:k] && !out[k]) out[k] = v;
    for (UIView *s in v.subviews) findViews(s, out, d + 1);
}

static void saveFile(void) {
    NSString *s = O.length > 150000 ? [[O substringToIndex:150000] stringByAppendingString:@"\n...(cut)"] : [O copy];
    NSMutableArray *paths = [NSMutableArray arrayWithObjects:
        [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/nxdump.txt"],
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"nxdump.txt"],
        @"/var/mobile/Documents/nxdump.txt", nil];
    NSString *hd = NSHomeDirectory();
    NSRange r = [hd rangeOfString:@"/Library/Boot/"];
    if (r.location != NSNotFound) [paths addObject:[[hd substringToIndex:r.location] stringByAppendingString:@"/Documents/nxdump.txt"]];
    for (NSString *p in paths) [s writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void report(UIViewController *h, NSString *why) {
    O = [NSMutableString new];
    gLines = 0;
    L(@"NXDump 0.2: %@", why);
    L(@"process=%@ iOS=%@", NSProcessInfo.processInfo.processName, UIDevice.currentDevice.systemVersion);

    NSMutableDictionary *v = [NSMutableDictionary dictionary];
    if (h.isViewLoaded) findViews(h.view, v, 0);
    L(@"found views: %@", [v.allKeys componentsJoinedByString:@", "]);
    if (v[@"SBDockView"]) { L(@"\n== DOCK VIEW TREE =="); viewTree(v[@"SBDockView"], 0, 5); }
    saveFile();

    NSMutableArray *objs = [NSMutableArray array], *labels = [NSMutableArray array];
    addObj(objs, labels, v[@"SBDockView"], @"dockView");
    addObj(objs, labels, v[@"SBDockIconListView"], @"dockIconListView");
    addObj(objs, labels, v[@"SBRootFolderView"], @"rootFolderView");
    addObj(objs, labels, v[@"SBIconScrollView"], @"iconScrollView");
    addObj(objs, labels, v[@"SBIconListView"], @"homeIconListView");
    for (NSString *iv in @[@"_iconManager", @"_rootFolder", @"_iconModel", @"_rootFolderController", @"_iconRepository"]) {
        Ivar x = class_getInstanceVariable(h.class, iv.UTF8String);
        if (x) addObj(objs, labels, object_getIvar(h, x), [@"home." stringByAppendingString:iv]);
    }
    NSArray *cands = @[@"model", @"dock", @"dockListModel", @"dockModel", @"layout", @"listLayout", @"layoutProvider",
                       @"listLayoutProvider", @"iconListLayoutProvider", @"layoutConfiguration", @"configuration",
                       @"folder", @"rootFolder", @"iconModel", @"iconManager", @"dockIconListView", @"dockListView",
                       @"rootFolderView", @"currentIconListView", @"layoutManager", @"iconImageInfo"];
    for (NSUInteger i = 0; i < objs.count && objs.count < 30; i++) {
        id o = objs[i];
        if (!isSB(o)) continue;
        for (NSString *c in cands) {
            id r = getObj(o, c);
            if (r && isSB(r)) addObj(objs, labels, r, [NSString stringWithFormat:@"%@.%@", labels[i], c]);
        }
    }

    L(@"\n== OBJECTS AND GETTER VALUES ==");
    NSMutableArray *classes = [NSMutableArray array];
    for (NSUInteger i = 0; i < objs.count; i++) {
        id o = objs[i];
        NSMutableString *chain = [NSMutableString string];
        for (Class c = object_getClass(o); c && isSBName(class_getName(c)); c = class_getSuperclass(c)) {
            if (chain.length) [chain appendString:@" : "];
            [chain appendFormat:@"%s", class_getName(c)];
        }
        L(@"\n# %@ : %@", labels[i], chain);
        for (Class c = object_getClass(o); c && isSBName(class_getName(c)); c = class_getSuperclass(c)) {
            if (![classes containsObject:c]) [classes addObject:c];
            unsigned n = 0;
            Method *ms = class_copyMethodList(c, &n);
            int printed = 0;
            for (unsigned j = 0; j < n && printed < 60; j++) {
                const char *sn = sel_getName(method_getName(ms[j]));
                if (!getterNameOK(sn)) continue;
                NSString *val = callGetter(o, method_getName(ms[j]));
                if (!val) continue;
                L(@"  %s = %@", sn, val);
                printed++;
            }
            free(ms);
        }
    }
    saveFile();

    L(@"\n== CLASS DETAILS ==");
    int cnt = 0;
    for (Class c in classes) {
        if (strncmp(class_getName(c), "NX", 2) == 0) continue;
        if (cnt++ >= 22) break;
        dumpFiltered(c);
    }
}

static void emit(void) {
    saveFile();
    NSString *s = O.length > 150000 ? [[O substringToIndex:150000] stringByAppendingString:@"\n...(cut)"] : [O copy];
    UIPasteboard.generalPasteboard.string = s;
    if (gLock) [NSFileManager.defaultManager removeItemAtPath:gLock error:nil];
}

static void toast(UIView *host) {
    if (!host) return;
    UILabel *l = [UILabel new];
    l.text = @"  NXDump 0.2: report copied to clipboard  ";
    l.textColor = UIColor.whiteColor;
    l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    l.font = [UIFont boldSystemFontOfSize:13];
    l.layer.cornerRadius = 10;
    l.clipsToBounds = YES;
    [l sizeToFit];
    l.frame = CGRectMake((host.bounds.size.width - l.bounds.size.width - 8) / 2, 60, l.bounds.size.width + 8, 30);
    [host addSubview:l];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [l removeFromSuperview]; });
}

static void tick(int n) {
    if (gDone) return;
    NSMutableArray *homes = [NSMutableArray array];
    for (UIWindow *w in allWindows()) walkVC(w.rootViewController, 1, homes);
    UIViewController *h = homes.firstObject;
    if (h && h.isViewLoaded) {
        gDone = YES;
        if (gLock) [@"running" writeToFile:gLock atomically:YES encoding:NSUTF8StringEncoding error:nil];
        report(h, @"home VC found");
        emit();
        toast(h.view);
        return;
    }
    if (n < 30) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ tick(n + 1); });
}

__attribute__((constructor)) static void init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!NSClassFromString(@"NXHomeScreenViewController")) return;
        // crash guard: if a previous run died mid-report, stay disabled
        gLock = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/nxdump-0.2.lock"];
        if ([NSFileManager.defaultManager fileExistsAtPath:gLock]) return;
        tick(0);
    });
}
