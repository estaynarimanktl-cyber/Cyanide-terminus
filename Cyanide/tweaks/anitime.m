//
//  anitime.m
//  AniTime lockscreen clock, RemoteCall-only port.
//
//  Mirrors the jailbreak AniTime (yandevelop): finds CSProminentTimeView
//  inside CSProminentDisplayView, hides the stock time, and installs a
//  container with one UIImageView per digit (anime character holding the
//  digit). Digit PNGs are shipped into SpringBoard as UIImages (themer
//  pattern). A 1s tick loop in the Cyanide app refreshes changed digits
//  and re-attaches the container if SpringBoard rebuilds the lockscreen
//  hierarchy across lock/unlock. Fallback host (no prominent views):
//  cover-sheet root view with a computed clock frame (axonlite pattern).
//

#import "anitime.h"
#import "remote_objc.h"
#import "sb_walk.h"
#import "../TaskRop/RemoteCall.h"
#import "../LogTextView.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <math.h>
#import <stdio.h>
#import <string.h>

typedef struct {
    double x, y, w, h;
} AniRect;

static const uint64_t kAniTimeContainerTag = 0x414E4954ULL; // "ANIT"
static const double kAniDigitAspect = 136.0 / 300.0;        // digit png w/h
static const double kAniColonRatio = 66.0 / 136.0;          // colon w / digit w

static uint64_t g_ani_container = 0;
static uint64_t g_ani_parent = 0;        // view hosting the container
static uint64_t g_ani_time_view = 0;     // hidden stock CSProminentTimeView
static uint64_t g_ani_digit_views[5] = {0}; // H1 H2 colon M1 M2
static uint64_t g_ani_images[10] = {0};
static uint64_t g_ani_colon_image = 0;
static bool g_ani_installed = false;
static bool g_ani_images_shipped = false;
static int g_ani_last_digits[4] = {-1, -1, -1, -1};
static unsigned long long g_ani_tick_count = 0;

// ---------------------------------------------------------------- helpers

static void ani_release(uint64_t obj)
{
    if (r_is_objc_ptr(obj)) r_msg2(obj, "release", 0, 0, 0, 0);
}

static uint64_t ani_msg0_main(uint64_t obj, const char *selName)
{
    if (!r_is_objc_ptr(obj) || !selName) return 0;
    if (!r_responds_main(obj, selName)) return 0;
    return r_msg2_main(obj, selName, 0, 0, 0, 0);
}

static void ani_class_name(uint64_t obj, char *out, size_t outLen)
{
    if (!out || outLen == 0) return;
    out[0] = '\0';
    if (!r_is_objc_ptr(obj)) return;
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", obj, 0, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(cls)) return;
    uint64_t name = r_dlsym_call(R_TIMEOUT, "class_getName", cls, 0, 0, 0, 0, 0, 0, 0);
    if (!name) return;
    uint64_t heap = r_dlsym_call(R_TIMEOUT, "strdup", name, 0, 0, 0, 0, 0, 0, 0);
    if (!heap) return;
    if (remote_read(heap, out, outLen - 1)) out[outLen - 1] = '\0';
    r_free(heap);
}

static bool ani_get_rect_main(uint64_t obj, const char *selName, AniRect *out)
{
    if (!r_is_objc_ptr(obj) || !out || !selName) return false;
    memset(out, 0, sizeof(*out));
    if (!r_responds_main(obj, selName)) return false;
    return r_msg2_main_struct_ret(obj, selName, out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static void ani_set_rect_main(uint64_t obj, const char *selName, AniRect rect)
{
    if (!r_is_objc_ptr(obj) || !selName) return;
    if (!r_responds_main(obj, selName)) return;
    r_msg2_main_raw(obj, selName, &rect, sizeof(rect), NULL, 0, NULL, 0, NULL, 0);
}

static bool ani_rect_valid(AniRect r)
{
    return isfinite(r.x) && isfinite(r.y) && isfinite(r.w) && isfinite(r.h) &&
           r.w > 1.0 && r.h > 1.0;
}

static double ani_screen_width(void)
{
    CGRect bounds = UIScreen.mainScreen.bounds;
    double w = bounds.size.width;
    if (!isfinite(w) || w < 100.0 || w > 2000.0) w = 390.0;
    return w;
}

static double ani_screen_height(void)
{
    CGRect bounds = UIScreen.mainScreen.bounds;
    double h = bounds.size.height;
    if (!isfinite(h) || h < 100.0 || h > 3000.0) h = 844.0;
    return h;
}

// Ships PNG bytes into SpringBoard, returns a retained SB UIImage* (+1).
static uint64_t ani_remote_image_from_png(NSData *bytes, const char *label)
{
    if (!bytes || bytes.length == 0 || bytes.length > 512 * 1024) {
        printf("[ANITIME] PNG size out of range label=%s size=%lu\n",
               label ?: "?", (unsigned long)bytes.length);
        return 0;
    }

    uint64_t remoteBuf = r_dlsym_call(R_TIMEOUT, "malloc",
                                      bytes.length, 0, 0, 0, 0, 0, 0, 0);
    if (!remoteBuf) {
        printf("[ANITIME] remote malloc(%lu) failed label=%s\n",
               (unsigned long)bytes.length, label ?: "?");
        return 0;
    }
    if (!remote_write(remoteBuf, bytes.bytes, bytes.length)) {
        printf("[ANITIME] remote_write failed label=%s\n", label ?: "?");
        r_free(remoteBuf);
        return 0;
    }

    uint64_t NSDataCls = r_class("NSData");
    uint64_t UIImageCls = r_class("UIImage");
    if (!r_is_objc_ptr(NSDataCls) || !r_is_objc_ptr(UIImageCls)) {
        printf("[ANITIME] missing NSData/UIImage class\n");
        r_free(remoteBuf);
        return 0;
    }

    uint64_t dataAlloc = r_msg2(NSDataCls, "alloc", 0, 0, 0, 0);
    uint64_t nsdata = r_is_objc_ptr(dataAlloc)
        ? r_msg2(dataAlloc, "initWithBytes:length:", remoteBuf, bytes.length, 0, 0)
        : 0;
    r_free(remoteBuf); // NSData copied the bytes

    if (!r_is_objc_ptr(nsdata)) {
        printf("[ANITIME] NSData init failed label=%s\n", label ?: "?");
        return 0;
    }

    uint64_t image = r_msg2(UIImageCls, "imageWithData:", nsdata, 0, 0, 0);
    if (r_is_objc_ptr(image)) r_msg2(image, "retain", 0, 0, 0, 0);
    r_msg2(nsdata, "release", 0, 0, 0, 0);

    if (!r_is_objc_ptr(image)) {
        printf("[ANITIME] UIImage decode failed for %s\n", label ?: "?");
        return 0;
    }
    return image;
}

static NSData *ani_load_asset_png(NSString *name)
{
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *path = [bundle pathForResource:name ofType:@"png" inDirectory:@"AniTimeAssets"];
    if (!path) path = [bundle pathForResource:name ofType:@"png"];
    if (!path) {
        printf("[ANITIME] asset missing in bundle: %s.png\n", name.UTF8String);
        return nil;
    }
    return [NSData dataWithContentsOfFile:path];
}

static bool ani_ship_images(void)
{
    if (g_ani_images_shipped) return true;
    for (int i = 0; i < 10; i++) {
        NSString *name = [NSString stringWithFormat:@"digit%d", i];
        NSData *data = ani_load_asset_png(name);
        if (!data) return false;
        char label[32];
        snprintf(label, sizeof(label), "digit%d", i);
        g_ani_images[i] = ani_remote_image_from_png(data, label);
        if (!r_is_objc_ptr(g_ani_images[i])) return false;
    }
    NSData *colon = ani_load_asset_png(@"colon");
    if (!colon) return false;
    g_ani_colon_image = ani_remote_image_from_png(colon, "colon");
    if (!r_is_objc_ptr(g_ani_colon_image)) return false;
    g_ani_images_shipped = true;
    printf("[ANITIME] digit images shipped into SpringBoard\n");
    return true;
}

// ------------------------------------------------------------ host finding

// Walks superviews of `view` looking for a CSProminentDisplayView ancestor.
static uint64_t ani_prominent_display_for_time_view(uint64_t timeView)
{
    uint64_t cur = ani_msg0_main(timeView, "superview");
    for (int depth = 0; depth < 8 && r_is_objc_ptr(cur); depth++) {
        char cls[128] = {0};
        ani_class_name(cur, cls, sizeof(cls));
        if (strcmp(cls, "CSProminentDisplayView") == 0) return cur;
        cur = ani_msg0_main(cur, "superview");
    }
    return 0;
}

// Fallback host: cover-sheet root view (axonlite pattern).
static uint64_t ani_coversheet_root_view(void)
{
    uint64_t app = ani_msg0_main(r_class("UIApplication"), "sharedApplication");
    uint64_t windows = ani_msg0_main(app, "windows");
    if (!r_is_objc_ptr(windows)) return 0;
    uint64_t count = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (count > 16) count = 16;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t win = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(win)) continue;
        char cls[128] = {0};
        ani_class_name(win, cls, sizeof(cls));
        if (strstr(cls, "CoverSheet") == NULL) continue;
        uint64_t rootVC = ani_msg0_main(win, "rootViewController");
        uint64_t view = ani_msg0_main(rootVC, "view");
        if (r_is_objc_ptr(view)) {
            printf("[ANITIME] fallback host: cover-sheet rootView window=%s\n", cls);
            return view;
        }
    }
    return 0;
}

// ---------------------------------------------------------------- updating

static void ani_current_digits(int out[4])
{
    NSDate *now = [NSDate date];
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDateComponents *comps = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute)
                                     fromDate:now];
    NSInteger hour = comps.hour % 24;
    NSInteger minute = comps.minute;
    out[0] = (int)(hour / 10);
    out[1] = (int)(hour % 10);
    out[2] = (int)(minute / 10);
    out[3] = (int)(minute % 10);
}

static void ani_refresh_digit_images(bool force)
{
    int digits[4];
    ani_current_digits(digits);
    const int viewForDigit[4] = {0, 1, 3, 4}; // index into g_ani_digit_views
    for (int i = 0; i < 4; i++) {
        uint64_t view = g_ani_digit_views[viewForDigit[i]];
        if (!r_is_objc_ptr(view)) continue;
        if (!force && digits[i] == g_ani_last_digits[i]) continue;
        uint64_t image = (digits[i] >= 0 && digits[i] <= 9) ? g_ani_images[digits[i]] : 0;
        if (r_is_objc_ptr(image) && r_responds_main(view, "setImage:")) {
            r_msg2_main(view, "setImage:", image, 0, 0, 0);
        }
        g_ani_last_digits[i] = digits[i];
    }
}

static void ani_sweep_orphan_containers(uint64_t parent)
{
    if (!r_is_objc_ptr(parent)) return;
    for (int i = 0; i < 8; i++) {
        uint64_t tagged = r_is_objc_ptr(parent) && r_responds_main(parent, "viewWithTag:")
            ? r_msg2_main(parent, "viewWithTag:", kAniTimeContainerTag, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(tagged)) break;
        if (tagged == g_ani_container) break;
        r_msg2_main(tagged, "setHidden:", 1, 0, 0, 0);
        r_msg2_main(tagged, "removeFromSuperview", 0, 0, 0, 0);
        printf("[ANITIME] swept orphan container=0x%llx\n", (unsigned long long)tagged);
    }
}

// ------------------------------------------------------------------- apply

bool anitime_is_installed(void)
{
    return g_ani_installed;
}

bool anitime_apply_in_session(void)
{
    if (!ani_ship_images()) {
        printf("[ANITIME] FAIL: could not ship digit images\n");
        return false;
    }

    // Already installed and still attached: just refresh digits.
    if (g_ani_installed && r_is_objc_ptr(g_ani_container) && r_is_objc_ptr(g_ani_parent)) {
        uint64_t sup = ani_msg0_main(g_ani_container, "superview");
        if (sup == g_ani_parent) {
            ani_refresh_digit_images(false);
            return true;
        }
        printf("[ANITIME] container detached (superview=%llx), rebuilding\n",
               (unsigned long long)sup);
        g_ani_installed = false;
    }

    uint64_t parent = 0;
    uint64_t timeView = 0;
    AniRect frame = {0, 0, 0, 0};
    bool prominentPath = false;

    uint64_t timeCls = r_class("CSProminentTimeView");
    if (r_is_objc_ptr(timeCls)) {
        uint64_t found[4] = {0};
        int n = sb_collect_views_in_windows_main(timeCls, found, 4);
        printf("[ANITIME] CSProminentTimeView candidates=%d\n", n);
        for (int i = 0; i < n; i++) {
            uint64_t display = ani_prominent_display_for_time_view(found[i]);
            if (!r_is_objc_ptr(display)) continue;
            AniRect tf = {0, 0, 0, 0};
            if (!ani_get_rect_main(found[i], "frame", &tf) || !ani_rect_valid(tf)) continue;
            AniRect converted = {0, 0, 0, 0};
            uint64_t target = display;
            bool ok = r_responds_main(found[i], "convertRect:toView:") &&
                r_msg2_main_struct_ret(found[i], "convertRect:toView:",
                                       &converted, sizeof(converted),
                                       &tf, sizeof(tf),
                                       &target, sizeof(target),
                                       NULL, 0, NULL, 0);
            if (!ok || !ani_rect_valid(converted)) continue;
            timeView = found[i];
            parent = display;
            frame = converted;
            prominentPath = true;
            printf("[ANITIME] prominent time frame x=%.1f y=%.1f w=%.1f h=%.1f\n",
                   frame.x, frame.y, frame.w, frame.h);
            break;
        }
    } else {
        printf("[ANITIME] CSProminentTimeView class missing (renamed on iOS 27?)\n");
    }

    if (!prominentPath) {
        parent = ani_coversheet_root_view();
        if (!r_is_objc_ptr(parent)) {
            printf("[ANITIME] FAIL: no cover-sheet host view found\n");
            return false;
        }
        double sw = ani_screen_width();
        double sh = ani_screen_height();
        double h = 110.0;
        double w = 300.0;
        if (w > sw - 24.0) w = sw - 24.0;
        frame = (AniRect){ (sw - w) / 2.0, sh * 0.14, w, h };
        printf("[ANITIME] fallback frame x=%.1f y=%.1f w=%.1f h=%.1f\n",
               frame.x, frame.y, frame.w, frame.h);
    }

    ani_sweep_orphan_containers(parent);

    // Hide the stock time (prominent path only).
    if (prominentPath && r_is_objc_ptr(timeView) && r_responds_main(timeView, "setHidden:")) {
        r_msg2_main(timeView, "setHidden:", 1, 0, 0, 0);
        g_ani_time_view = timeView;
    }

    // Layout: digit height = frame height; shrink if the row is too wide.
    double digitH = frame.h;
    double digitW = digitH * kAniDigitAspect;
    double colonW = digitW * kAniColonRatio;
    double overlap = digitW * 0.045;
    double totalW = digitW * 4.0 + colonW - overlap * 2.0;
    if (totalW > frame.w && totalW > 1.0) {
        double scale = frame.w / totalW;
        digitW *= scale;
        colonW *= scale;
        overlap *= scale;
        digitH = digitW / kAniDigitAspect;
        totalW = digitW * 4.0 + colonW - overlap * 2.0;
    }
    double originX = frame.x + (frame.w - totalW) / 2.0;
    double originY = frame.y + (frame.h - digitH) / 2.0;

    // Container.
    uint64_t UIViewCls = r_class("UIView");
    uint64_t alloc = r_is_objc_ptr(UIViewCls) ? r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0) : 0;
    uint64_t container = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(container)) {
        printf("[ANITIME] FAIL: container allocation failed\n");
        return false;
    }
    AniRect containerFrame = { originX, originY, totalW, digitH };
    ani_set_rect_main(container, "setFrame:", containerFrame);
    r_msg2_main(container, "setTag:", kAniTimeContainerTag, 0, 0, 0);
    r_msg2_main(container, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(container, "setClipsToBounds:", 0, 0, 0, 0);
    uint64_t UIColorCls = r_class("UIColor");
    uint64_t clear = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(clear)) r_msg2_main(container, "setBackgroundColor:", clear, 0, 0, 0);
    r_msg2_main(parent, "addSubview:", container, 0, 0, 0);
    r_msg2_main(parent, "bringSubviewToFront:", container, 0, 0, 0);
    ani_release(container); // parent owns it now; our static ptr is non-owning

    // Digit image views.
    uint64_t UIImageViewCls = r_class("UIImageView");
    if (!r_is_objc_ptr(UIImageViewCls)) {
        printf("[ANITIME] FAIL: UIImageView class missing\n");
        r_msg2_main(container, "removeFromSuperview", 0, 0, 0, 0);
        return false;
    }
    const double widths[5] = { digitW, digitW, colonW, digitW, digitW };
    double xs[5];
    xs[0] = 0;
    xs[1] = xs[0] + widths[0];
    xs[2] = xs[1] + widths[1] - overlap;
    xs[3] = xs[2] + widths[2] - overlap;
    xs[4] = xs[3] + widths[3];

    for (int i = 0; i < 5; i++) g_ani_digit_views[i] = 0;
    bool viewsOk = true;
    for (int i = 0; i < 5; i++) {
        uint64_t image = (i == 2) ? g_ani_colon_image : g_ani_images[0];
        uint64_t allocV = r_msg2_main(UIImageViewCls, "alloc", 0, 0, 0, 0);
        uint64_t view = r_is_objc_ptr(allocV)
            ? r_msg2_main(allocV, "initWithImage:", image, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(view)) { viewsOk = false; break; }
        AniRect vf = { xs[i], 0, widths[i], digitH };
        ani_set_rect_main(view, "setFrame:", vf);
        r_msg2_main(view, "setContentMode:", 1, 0, 0, 0); // ScaleAspectFit
        r_msg2_main(view, "setUserInteractionEnabled:", 0, 0, 0, 0);
        r_msg2_main(container, "addSubview:", view, 0, 0, 0);
        ani_release(view); // container owns it; static ptr is non-owning
        g_ani_digit_views[i] = view;
    }
    if (!viewsOk) {
        printf("[ANITIME] FAIL: digit view creation failed\n");
        r_msg2_main(container, "removeFromSuperview", 0, 0, 0, 0);
        g_ani_container = 0;
        g_ani_parent = 0;
        return false;
    }

    g_ani_container = container;
    g_ani_parent = parent;
    g_ani_installed = true;
    for (int i = 0; i < 4; i++) g_ani_last_digits[i] = -1;
    ani_refresh_digit_images(true);

    int digits[4];
    ani_current_digits(digits);
    printf("[ANITIME] installed prominent=%d container=0x%llx parent=0x%llx digits=%d%d:%d%d "
           "digitW=%.1f digitH=%.1f totalW=%.1f\n",
           prominentPath ? 1 : 0,
           (unsigned long long)g_ani_container,
           (unsigned long long)g_ani_parent,
           digits[0], digits[1], digits[2], digits[3],
           digitW, digitH, totalW);
    log_user("[ANITIME] AniTime lockscreen clock installed (digits %d%d:%d%d).\n",
             digits[0], digits[1], digits[2], digits[3]);
    return true;
}

bool anitime_tick_in_session(void)
{
    if (!g_ani_installed) return anitime_apply_in_session();

    g_ani_tick_count++;

    // Cheap path: refresh changed digits every tick.
    ani_refresh_digit_images(false);

    // Heartbeat every ~30 ticks: verify attachment and stock-clock hiding.
    if (g_ani_tick_count % 30 == 0) {
        uint64_t sup = ani_msg0_main(g_ani_container, "superview");
        if (sup != g_ani_parent) {
            printf("[ANITIME] heartbeat: container detached, re-applying\n");
            g_ani_installed = false;
            return anitime_apply_in_session();
        }
        if (r_is_objc_ptr(g_ani_time_view) && r_responds_main(g_ani_time_view, "isHidden")) {
            uint64_t hidden = r_msg2_main(g_ani_time_view, "isHidden", 0, 0, 0, 0);
            if (!hidden) {
                printf("[ANITIME] heartbeat: stock time visible again, hiding\n");
                r_msg2_main(g_ani_time_view, "setHidden:", 1, 0, 0, 0);
            }
        }
    }
    return true;
}

bool anitime_stop_in_session(void)
{
    bool ok = true;
    if (r_is_objc_ptr(g_ani_container)) {
        if (r_responds_main(g_ani_container, "removeFromSuperview")) {
            r_msg2_main(g_ani_container, "removeFromSuperview", 0, 0, 0, 0);
        }
    }
    if (r_is_objc_ptr(g_ani_time_view) && r_responds_main(g_ani_time_view, "setHidden:")) {
        r_msg2_main(g_ani_time_view, "setHidden:", 0, 0, 0, 0);
    }
    printf("[ANITIME] stopped, stock clock restored\n");
    anitime_forget_remote_state();
    return ok;
}

bool anitime_stop_in_session_fast(void)
{
    anitime_forget_remote_state();
    return true;
}

void anitime_forget_remote_state(void)
{
    g_ani_container = 0;
    g_ani_parent = 0;
    g_ani_time_view = 0;
    for (int i = 0; i < 5; i++) g_ani_digit_views[i] = 0;
    // Remote images/views belong to the (possibly dead) SpringBoard
    // session: drop pointers without releasing.
    for (int i = 0; i < 10; i++) g_ani_images[i] = 0;
    g_ani_colon_image = 0;
    g_ani_images_shipped = false;
    g_ani_installed = false;
    for (int i = 0; i < 4; i++) g_ani_last_digits[i] = -1;
    g_ani_tick_count = 0;
}
