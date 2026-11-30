// ipa-keychain: a file-backed keychain for ad-hoc signed Mac Catalyst apps.
//
// WHY
// An app installed by ipa-install-on-mac is signed ad-hoc, so it has no
// application-identifier and no keychain-access-groups (AMFI refuses to
// spawn a process that claims them without a provisioning profile; measured
// 2026-09-06). Mac Catalyst apps always use the data protection keychain
// (TN3137), which needs exactly those, so every SecItemAdd answers -34018
// errSecMissingEntitlement and a login never survives a relaunch. PlayCover's
// PlayTools solves this with PlayChain, a replacement keychain; this is the
// same idea in C with no dependencies: the four SecItem entry points are
// interposed (dyld __interpose, honoured for a dylib linked into the app,
// which is how ipa-install-on-mac loads it) and generic/internet password
// items live in a binary plist inside the app's own sandbox container, mode
// 0600. Certificates and identities pass through to the real implementation
// unchanged. Keys go to the real keychain first and are kept here only when
// it refuses them for the missing entitlement (see "Keys" below), so an app
// that expects a SecKeyRef gets one or the real error, never a dictionary.
//
// WHAT IT IS NOT
// Not the keychain's security: items rest on disk protected by the sandbox
// container and file permissions, not by the login password or the Secure
// Enclave. A token stolen from ~/Library/Containers/<bundle id>/Data is a
// token; the same is true of PlayChain. A key asked for in the Secure Enclave
// is made as an ordinary key and its private half rests in the same file.
//
// SEMANTICS KEPT (enough for GTMAppAuth / Google Sign-In and most apps)
//   - matching: every attribute key present in the query must be CFEqual to
//     the item's; kSecReturn*, kSecMatch*, kSecUse*, access group, sync,
//     accessibility and access control are ignored
//   - SecItemAdd refuses a duplicate on the class's primary keys
//     (account+service for generic passwords; account+server+protocol+
//     authentication type+port+path+security domain for internet passwords)
//   - kSecReturnData / kSecReturnAttributes / kSecReturnPersistentRef /
//     kSecMatchLimit are honoured; kSecReturnRef returns the attributes
//     dictionary (no real SecKeychainItemRef exists for these items)
//   - kSecValuePersistentRef in a query finds the item it was returned for
//   - accessibility and sync are stored and returned (never matched on), and
//     an item that never set them answers the keychain's defaults, as a real
//     keychain does; see stored_key() for the crash that taught this. An
//     item added with kSecAttrAccessControl (not a plist value, so not
//     stored) reads back as the default class, not the one it implied
//   - every item carries kSecAttrAccessGroup, the caller's if it gave one, else
//     a synthetic "<seed>.<bundle id>" whose 10-character seed is stable per
//     bundle id and shaped like a team identifier; see access_group() for the
//     sign-in that needs it
//
// Build (ipa-install-on-mac does this at install time):
//   xcrun clang -target arm64-apple-ios14.0-macabi -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
//     -O2 -Wall -dynamiclib -framework CoreFoundation -framework Security \
//     -install_name @executable_path/Frameworks/libipakeychain.dylib -o libipakeychain.dylib ipa-keychain.c

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <pthread.h>
#include <sys/stat.h>
#include <stdarg.h>
#include <unistd.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = \
    { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableArrayRef g_items = NULL;   // CFMutableDictionaryRef per item
static char g_path[PATH_MAX];
// The id this shim gives an item, so a persistent ref can name it again. It
// is stripped from everything handed back to the app.
static CFStringRef kIdKey = CFSTR("_ipa_keychain_id");

// ── Where it all lives ──────────────────────────────────────────────────────

static void store_path(void) {
    if (g_path[0]) return;
    CFURLRef home = CFCopyHomeDirectoryURL();   // the sandbox container's Data dir
    char base[PATH_MAX] = "/tmp";
    if (home) { CFURLGetFileSystemRepresentation(home, true, (UInt8 *)base, sizeof base); CFRelease(home); }
    snprintf(g_path, sizeof g_path, "%s/Library/Application Support/ipa-keychain/items.plist", base);
}

// The log and the DEBUG switch sit beside the store, in the same directory.
static bool sibling_of_store(char *out, size_t n, const char *name) {
    store_path();
    strlcpy(out, g_path, n);
    char *slash = strrchr(out, '/');
    if (!slash) return false;
    strlcpy(slash + 1, name, n - (size_t)(slash + 1 - out));
    return true;
}

// ── Optional logging (diagnosis) ────────────────────────────────────────────
// On when IPA_KEYCHAIN_LOG is set, or when a file named DEBUG sits beside the
// store (touch it in the app's container to trace without relaunching a shell).
// One line per call: op, class, account, service, whether a secret was carried,
// how many items matched, and the return code. Never the secret bytes.
#define LOG_MAX_BYTES (256 * 1024)
static char g_log[PATH_MAX];
static int g_log_on = -1;

static bool log_enabled(void) {
    if (g_log_on < 0) {
        char dbg[PATH_MAX];
        struct stat st;
        g_log_on = getenv("IPA_KEYCHAIN_LOG") ? 1 : 0;
        if (sibling_of_store(dbg, sizeof dbg, "DEBUG") && stat(dbg, &st) == 0) g_log_on = 1;
        sibling_of_store(g_log, sizeof g_log, "log.txt");
    }
    return g_log_on > 0;
}

static void klog(const char *fmt, ...) {
    if (!log_enabled()) return;
    struct stat st;
    if (stat(g_log, &st) == 0 && st.st_size > LOG_MAX_BYTES) {   // one generation, then overwritten
        char old[PATH_MAX];
        snprintf(old, sizeof old, "%s.1", g_log);
        rename(g_log, old);
    }
    FILE *f = fopen(g_log, "a");
    if (!f) return;
    fchmod(fileno(f), 0600);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

// A query attribute as a C string, for the log only (svce/acct are CFStrings).
static void cfstr(CFDictionaryRef d, CFStringRef key, char *out, size_t n) {
    out[0] = 0;
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    if (v && CFGetTypeID(v) == CFStringGetTypeID()) CFStringGetCString(v, out, (CFIndex)n, kCFStringEncodingUTF8);
    else if (v) strlcpy(out, "<non-string>", n);
}

// The query's key NAMES (never values), for the trace: which attributes a
// caller asked for is what explains a crash on a returned dictionary.
static void keys_of(CFDictionaryRef d, char *out, size_t n) {
    out[0] = 0;
    if (!d) return;
    CFIndex c = CFDictionaryGetCount(d);
    const void **keys = malloc(sizeof(void *) * (size_t)(c ? c : 1));
    CFDictionaryGetKeysAndValues(d, keys, NULL);
    for (CFIndex i = 0; i < c; i++) {
        char k[64] = "?";
        if (CFGetTypeID(keys[i]) == CFStringGetTypeID()) CFStringGetCString(keys[i], k, sizeof k, kCFStringEncodingUTF8);
        if (out[0]) strlcat(out, ",", n);
        strlcat(out, k, n);
    }
    free(keys);
}

static const char *cls_of(CFDictionaryRef d) {
    CFTypeRef c = d ? CFDictionaryGetValue(d, kSecClass) : NULL;
    if (!c) return "genp?";
    if (CFEqual(c, kSecClassGenericPassword)) return "genp";
    if (CFEqual(c, kSecClassInternetPassword)) return "inet";
    return "other";
}

// What every entry point logs: the operation and the item it names. How the
// call ended differs per operation and arrives already formatted.
static void log_call(const char *op, CFDictionaryRef q, const char *fmt, ...) {
    if (!log_enabled()) return;
    char account[256], service[256], outcome[1024];
    cfstr(q, kSecAttrAccount, account, sizeof account);
    cfstr(q, kSecAttrService, service, sizeof service);
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(outcome, sizeof outcome, fmt, ap);
    va_end(ap);
    klog("%s %s acct=%s svce=%s %s", op, cls_of(q), account, service, outcome);
}

// ── Storage ─────────────────────────────────────────────────────────────────

// The container starts without Library/Application Support: make every level.
static void ensure_dir(const char *file) {
    char dir[PATH_MAX]; strlcpy(dir, file, sizeof dir);
    char *slash = strrchr(dir, '/'); if (!slash) return; *slash = 0;
    char *p = dir + 1;
    for (;;) {
        char *next = strchr(p, '/');
        if (next) *next = 0;
        mkdir(dir, 0700);
        if (!next) break;
        *next = '/'; p = next + 1;
    }
}

static bool plist_value(CFTypeRef v) {
    CFTypeID t = CFGetTypeID(v);
    return t == CFStringGetTypeID() || t == CFDataGetTypeID() || t == CFNumberGetTypeID()
        || t == CFBooleanGetTypeID() || t == CFDateGetTypeID();
}

static void load_items(void) {
    if (g_items) return;
    store_path();
    g_items = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    FILE *f = fopen(g_path, "rb");
    if (!f) return;
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    if (n <= 0 || n > 64 * 1024 * 1024) { fclose(f); return; }
    UInt8 *buf = malloc((size_t)n);
    size_t got = fread(buf, 1, (size_t)n, f); fclose(f);
    CFDataRef data = CFDataCreateWithBytesNoCopy(kCFAllocatorDefault, buf, (CFIndex)got, kCFAllocatorMalloc);
    CFPropertyListRef pl = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (pl && CFGetTypeID(pl) == CFArrayGetTypeID()) {
        CFIndex count = CFArrayGetCount(pl);
        for (CFIndex i = 0; i < count; i++) {
            CFTypeRef e = CFArrayGetValueAtIndex(pl, i);
            if (CFGetTypeID(e) != CFDictionaryGetTypeID()) continue;
            CFMutableDictionaryRef m = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, e);
            CFArrayAppendValue(g_items, m); CFRelease(m);
        }
    }
    if (pl) CFRelease(pl);
}

static void copy_plistable(const void *key, const void *value, void *ctx) {
    if (CFGetTypeID(key) == CFStringGetTypeID() && plist_value(value))
        CFDictionarySetValue((CFMutableDictionaryRef)ctx, key, value);
}

static void save_items(void) {
    CFIndex count = CFArrayGetCount(g_items);
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, count, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < count; i++) {
        CFMutableDictionaryRef clean = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionaryApplyFunction(CFArrayGetValueAtIndex(g_items, i), copy_plistable, clean);
        CFArrayAppendValue(out, clean); CFRelease(clean);
    }
    CFDataRef data = CFPropertyListCreateData(kCFAllocatorDefault, out, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    CFRelease(out);
    if (!data) return;
    ensure_dir(g_path);
    // Written whole, then renamed: a crash mid-write cannot truncate the store.
    char tmp[PATH_MAX]; snprintf(tmp, sizeof tmp, "%s.tmp", g_path);
    FILE *f = fopen(tmp, "wb");
    if (f) {
        fchmod(fileno(f), 0600);
        fwrite(CFDataGetBytePtr(data), 1, (size_t)CFDataGetLength(data), f);
        fclose(f);
        rename(tmp, g_path);
    }
    CFRelease(data);
}

// ── Access group ────────────────────────────────────────────────────────────
// Google's SSO layer opens with a "bundleSeedID" probe: add an item, read its
// attributes back, take the text before the first dot as the team seed, and
// build the shared account group from it. Measured 2026-09-06 on a real
// tweaked app: with no access group returned the seed was empty and "Sign in"
// showed nothing, while a keychain-fix tweak whose probe FAILED outright made
// the app fall back to a no-SSO path that did show the selector. A real
// keychain never answers that probe without a group, so neither does this one.
static CFStringRef g_group = NULL;

static CFStringRef access_group(void) {
    if (g_group) return g_group;
    CFBundleRef mb = CFBundleGetMainBundle();
    CFStringRef bid = mb ? CFBundleGetIdentifier(mb) : NULL;
    char id[512] = "app";
    if (bid) CFStringGetCString(bid, id, sizeof id, kCFStringEncodingUTF8);
    unsigned long long h = 1469598103934665603ULL;            // FNV-1a over the bundle id
    for (const char *c = id; *c; c++) { h ^= (unsigned char)*c; h *= 1099511628211ULL; }
    static const char alpha[] = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    char seed[11];
    for (int i = 0; i < 10; i++) { seed[i] = alpha[h % 32]; h /= 32; }
    seed[10] = 0;
    char buf[600]; snprintf(buf, sizeof buf, "%s.%s", seed, id);
    g_group = CFStringCreateWithCString(kCFAllocatorDefault, buf, kCFStringEncodingUTF8);
    return g_group;
}

// ── Matching ────────────────────────────────────────────────────────────────

static bool is_password_class(CFDictionaryRef q) {
    CFTypeRef c = CFDictionaryGetValue(q, kSecClass);
    if (!c) return true;                       // Security's default is generic password
    return CFEqual(c, kSecClassGenericPassword) || CFEqual(c, kSecClassInternetPassword);
}

static CFStringRef item_class(CFDictionaryRef q) {
    CFTypeRef c = CFDictionaryGetValue(q, kSecClass);
    return c ? (CFStringRef)c : kSecClassGenericPassword;
}

// Security names every key that is a request rather than an attribute with
// a prefix: "u_" use (kSecUseNoAuthenticationUI is "u_NoAuthUI"), "m_" match,
// "r_" return, "v_" value; attributes are four-letter codes ("acct", "svce",
// "agrp", "pdmn"). Read from the macOS 27.3 SDK's constants, 2026-11-27. A
// flag missing from the list below used to be matched as an attribute no item
// has, so a query carrying kSecUseNoAuthenticationUI, kSecUseKeychain,
// kSecMatchHostOrSubdomainOfHost or a kSecMatchSubject* key never found the
// item it had stored, and the app saw a signed-out state at every launch.
static bool is_request_flag(CFTypeRef key) {
    if (CFGetTypeID(key) != CFStringGetTypeID() || CFStringGetLength(key) < 3) return false;
    UniChar c[2];
    CFStringGetCharacters(key, CFRangeMake(0, 2), c);
    return c[1] == '_' && (c[0] == 'u' || c[0] == 'm' || c[0] == 'r' || c[0] == 'v');
}

// Keys in a query that do not describe the item.
static bool ignored_key(CFTypeRef key) {
    if (is_request_flag(key)) return true;
    static CFTypeRef ignore[64]; static int n = -1;
    if (n < 0) {
        n = 0;
        // Four of these are spelled out rather than named: Mac Catalyst has no
        // kSecMatchDiacriticInsensitive or kSecMatchWidthInsensitive (macOS
        // only) and deprecated kSecUseItemList and kSecUseOperationPrompt out
        // of itself -- but an app can still pass them, so they still count as
        // ignored. A constant the running OS lacks is NULL and is skipped.
        CFTypeRef list[] = { kSecClass, kSecReturnData, kSecReturnAttributes, kSecReturnRef, kSecReturnPersistentRef,
            kSecMatchLimit, kSecMatchCaseInsensitive, kSecMatchPolicy, kSecMatchItemList, kSecMatchSearchList,
            kSecMatchIssuers, kSecMatchEmailAddressIfPresent, kSecMatchSubjectContains, kSecMatchTrustedOnly,
            kSecMatchValidOnDate, kSecUseAuthenticationUI, kSecUseAuthenticationContext, kSecUseDataProtectionKeychain,
            CFSTR("u_OpPrompt"), CFSTR("u_ItemList"), CFSTR("m_DiacriticInsensitive"), CFSTR("m_WidthInsensitive"),
            kSecAttrAccessGroup, kSecAttrSynchronizable, kSecAttrAccessible, kSecAttrAccessControl,
            kSecValueData, kSecValueRef, kSecValuePersistentRef, kSecAttrCreationDate, kSecAttrModificationDate, kIdKey };
        for (size_t i = 0; i < sizeof list / sizeof list[0] && n < 64; i++) if (list[i]) ignore[n++] = list[i];
    }
    for (int i = 0; i < n; i++) if (CFEqual(key, ignore[i])) return true;
    return false;
}

// Keys an item KEEPS: everything that describes it, the secret, and the two
// attributes a real keychain stores on every item and always returns --
// accessibility (pdmn) and sync -- even though matching ignores both. Google's
// SSO layer reads an item back with kSecReturnAttributes and CFEquals its
// accessibility against the class it wants; with none stored that is
// CFEqual(NULL, ...) and the app traps on its second launch (measured
// 2026-09-16, Google Photos 7.92: signed in fine, then EXC_BREAKPOINT on
// com.google.ssoauth.KeychainOperationQueue at every relaunch).
static bool stored_key(CFTypeRef key, CFTypeRef value) {
    if (CFEqual(key, kSecValueData)) return true;
    if (CFEqual(key, kSecAttrAccessible)) return CFGetTypeID(value) == CFStringGetTypeID();
    if (CFEqual(key, kSecAttrSynchronizable))
        return CFGetTypeID(value) == CFBooleanGetTypeID() || CFGetTypeID(value) == CFNumberGetTypeID();
    return !ignored_key(key);
}

// Every key worth keeping, from a caller's attributes into an item: what
// SecItemAdd stores and what SecItemUpdate overwrites are the same set.
static void copy_stored(const void *key, const void *value, void *ctx) {
    if (stored_key(key, value)) CFDictionarySetValue((CFMutableDictionaryRef)ctx, key, value);
}

// What a real keychain answers for an item that never set them: the default
// accessibility, kSecAttrAccessibleWhenUnlocked, and not synchronizable.
static void add_defaults(CFMutableDictionaryRef out) {
    if (!CFDictionaryContainsKey(out, kSecAttrAccessible))
        CFDictionarySetValue(out, kSecAttrAccessible, kSecAttrAccessibleWhenUnlocked);
    if (!CFDictionaryContainsKey(out, kSecAttrSynchronizable)) {
        int zero = 0;
        CFNumberRef z = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &zero);
        CFDictionarySetValue(out, kSecAttrSynchronizable, z);
        CFRelease(z);
    }
}

struct match_ctx { CFDictionaryRef item; bool ok; };
static void match_key(const void *key, const void *value, void *ctx) {
    struct match_ctx *m = ctx;
    if (!m->ok || ignored_key(key)) return;
    CFTypeRef have = CFDictionaryGetValue(m->item, key);
    if (!have || !CFEqual(have, value)) m->ok = false;
}

static bool item_matches(CFDictionaryRef item, CFDictionaryRef query) {
    if (!CFEqual(item_class(item), item_class(query))) return false;
    CFTypeRef pref = CFDictionaryGetValue(query, kSecValuePersistentRef);
    if (pref) {
        CFTypeRef id = CFDictionaryGetValue(item, kIdKey);
        if (!id || CFGetTypeID(pref) != CFDataGetTypeID()) return false;
        CFStringRef s = CFStringCreateFromExternalRepresentation(kCFAllocatorDefault, pref, kCFStringEncodingUTF8);
        bool same = s && CFEqual(s, id); if (s) CFRelease(s);
        if (!same) return false;
    }
    struct match_ctx m = { item, true };
    CFDictionaryApplyFunction(query, match_key, &m);
    return m.ok;
}

static CFMutableArrayRef find_matches(CFDictionaryRef query) {
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFIndex count = CFArrayGetCount(g_items);
    for (CFIndex i = 0; i < count; i++) {
        CFDictionaryRef it = CFArrayGetValueAtIndex(g_items, i);
        if (item_matches(it, query)) CFArrayAppendValue(out, it);
    }
    return out;
}

// Primary keys per class: two items are the same item when these agree
// (absent on both sides counts as agreeing, as the keychain's empty string).
static bool same_primary(CFDictionaryRef a, CFDictionaryRef b) {
    CFStringRef cls = item_class(a);
    if (!CFEqual(cls, item_class(b))) return false;
    CFTypeRef genp[] = { kSecAttrAccount, kSecAttrService, NULL };
    CFTypeRef inet[] = { kSecAttrAccount, kSecAttrServer, kSecAttrProtocol, kSecAttrAuthenticationType,
                         kSecAttrPort, kSecAttrPath, kSecAttrSecurityDomain, NULL };
    CFTypeRef *keys = CFEqual(cls, kSecClassInternetPassword) ? inet : genp;
    for (int i = 0; keys[i]; i++) {
        CFTypeRef x = CFDictionaryGetValue(a, keys[i]), y = CFDictionaryGetValue(b, keys[i]);
        if (!x && !y) continue;
        if (!x || !y || !CFEqual(x, y)) return false;
    }
    return true;
}

// ── Result formatting ───────────────────────────────────────────────────────

static bool flag(CFDictionaryRef q, CFStringRef key) {
    CFTypeRef v = CFDictionaryGetValue(q, key);
    return v && CFGetTypeID(v) == CFBooleanGetTypeID() && CFBooleanGetValue(v);
}

static CFDataRef persistent_ref(CFDictionaryRef item) {
    CFTypeRef id = CFDictionaryGetValue(item, kIdKey);
    if (!id) return NULL;
    return CFStringCreateExternalRepresentation(kCFAllocatorDefault, id, kCFStringEncodingUTF8, 0);
}

// One item, shaped the way the query asked for it: the bare secret, a bare
// persistent ref, or the attributes (with the secret, and the ref, if asked).
static CFTypeRef format_item(CFDictionaryRef item, CFDictionaryRef q) {
    bool wantData = flag(q, kSecReturnData), wantAttrs = flag(q, kSecReturnAttributes);
    bool wantRef = flag(q, kSecReturnRef), wantPRef = flag(q, kSecReturnPersistentRef);
    CFTypeRef data = CFDictionaryGetValue(item, kSecValueData);
    if (wantData && !wantAttrs && !wantRef && !wantPRef) return data ? CFRetain(data) : NULL;
    if (wantPRef && !wantAttrs && !wantRef && !wantData) return persistent_ref(item);
    CFMutableDictionaryRef out = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, item);
    CFDictionaryRemoveValue(out, kIdKey);
    if (!CFDictionaryContainsKey(out, kSecAttrAccessGroup)) CFDictionarySetValue(out, kSecAttrAccessGroup, access_group());
    add_defaults(out);
    if (!wantData) CFDictionaryRemoveValue(out, kSecValueData);
    if (wantPRef) { CFDataRef p = persistent_ref(item); if (p) { CFDictionarySetValue(out, kSecValuePersistentRef, p); CFRelease(p); } }
    return out;
}

// ── The real keychain, for the classes the shim does not keep ───────────────
// Keys, certificates and identities go on to Security -- but not by calling
// SecItemCopyMatching by name. That call goes through this library's symbol
// pointer (__got), which dyld binds to the real function (an interposing
// image is never interposed itself) and which a tweak that hooks by
// rewriting symbol pointers, fishhook style, rewrites in every image, this
// one included. Watusi's libWatusiToolsSL does exactly that, and the
// "original" it keeps is the main executable's pointer, which dyld had
// already aimed at this shim: the tweak called the shim, the shim passed a
// key query on to the tweak, and WhatsApp 26.42.77 overflowed its stack
// 6,679 calls deep at every launch (measured 2026-11-11; reproduced by
// test/keychain-rebind.sh).
//
// So the real functions are kept in ordinary data instead. dyld binds these
// pointers when it loads the image, before any initializer can run, with the
// same no-self-interposing rule; fishhook-style hooks walk only the
// symbol-pointer sections, never __data (a hooker that rewrote every bind by
// name would reach these too; none is known). volatile stops the compiler
// folding a call back into one through __got. Not dlsym: from inside an
// interposing image every form of it -- the Security handle, RTLD_DEFAULT,
// RTLD_NEXT -- answers the interposed function, i.e. this shim, and the
// passthrough became a call to itself (measured on macOS 27.3, same day).
static struct {
    OSStatus (*volatile copy)(CFDictionaryRef, CFTypeRef *);
    OSStatus (*volatile add)(CFDictionaryRef, CFTypeRef *);
    OSStatus (*volatile update)(CFDictionaryRef, CFDictionaryRef);
    OSStatus (*volatile del)(CFDictionaryRef);
    SecKeyRef (*volatile keygen)(CFDictionaryRef, CFErrorRef *);
} g_real = { SecItemCopyMatching, SecItemAdd, SecItemUpdate, SecItemDelete, SecKeyCreateRandomKey };

// ── Keys ────────────────────────────────────────────────────────────────────
// A permanent key is a keychain item, so SecKeyCreateRandomKey fails in an
// ad-hoc signed app exactly as SecItemAdd does: -34018 "failed to add key to
// keychain", for a Secure Enclave key and for a plain one alike. Watusi's
// licence login looks its device key up by tag, asks for one in the Secure
// Enclave, then for a plain permanent one, and with both refused the login
// page closes back to "Log in to your account" (WhatsApp 26.46.74, measured
// 2026-12-01; Scripts/probes/keychain-keys reproduces the three calls).
//
// So: the real call runs first, and only its -34018 is answered here. The key
// is made in memory as a plain key of the same type and size, its private
// half is kept as a kSecClassKey item beside the passwords, and a later
// SecItemCopyMatching for the tag rebuilds the SecKeyRef from it. A lookup is
// answered here only when a key was kept here; otherwise it goes to the real
// keychain as before.

static bool is_key_class(CFDictionaryRef q) {
    CFTypeRef c = q ? CFDictionaryGetValue(q, kSecClass) : NULL;
    return c && CFEqual(c, kSecClassKey);
}

static bool truthy(CFDictionaryRef d, CFStringRef key) {
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    if (!v) return false;
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) return CFBooleanGetValue(v);
    int n = 0;
    return CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberIntType, &n) && n != 0;
}

// An attribute as apps pass it: a tag is CFData by contract and a CFString in
// much real code; key types and classes are CFStrings holding numbers and
// sometimes passed as the numbers. Compared as bytes of text.
static CFDataRef as_bytes(CFTypeRef v) {
    if (!v) return NULL;
    if (CFGetTypeID(v) == CFDataGetTypeID()) return CFRetain(v);
    if (CFGetTypeID(v) == CFStringGetTypeID())
        return CFStringCreateExternalRepresentation(kCFAllocatorDefault, v, kCFStringEncodingUTF8, 0);
    if (CFGetTypeID(v) == CFNumberGetTypeID()) {
        CFStringRef s = CFStringCreateWithFormat(kCFAllocatorDefault, NULL, CFSTR("%@"), v);
        CFDataRef d = CFStringCreateExternalRepresentation(kCFAllocatorDefault, s, kCFStringEncodingUTF8, 0);
        CFRelease(s);
        return d;
    }
    return NULL;
}

static bool same_bytes(CFTypeRef a, CFTypeRef b) {
    CFDataRef x = as_bytes(a), y = as_bytes(b);
    bool same = x && y && CFEqual(x, y);
    if (x) CFRelease(x);
    if (y) CFRelease(y);
    return same;
}

// A kept key answers a query that names it: by persistent ref, or by the tag,
// label, public-key hash and type the query gives (each only if given). The
// rest of a key query (size, usage flags, token, access control) describes
// how the key was asked for, not which key it is. A private key also answers
// a query for its public half; a kept public key never answers for a private.
static bool key_matches(CFDictionaryRef item, CFDictionaryRef query) {
    if (!is_key_class(item)) return false;
    CFTypeRef pref = CFDictionaryGetValue(query, kSecValuePersistentRef);
    if (pref) {
        CFTypeRef id = CFDictionaryGetValue(item, kIdKey);
        if (!id || CFGetTypeID(pref) != CFDataGetTypeID()) return false;
        CFStringRef s = CFStringCreateFromExternalRepresentation(kCFAllocatorDefault, pref, kCFStringEncodingUTF8);
        bool same = s && CFEqual(s, id); if (s) CFRelease(s);
        if (!same) return false;
    }
    CFTypeRef named[] = { kSecAttrApplicationTag, kSecAttrLabel, kSecAttrApplicationLabel, kSecAttrKeyType };
    for (size_t i = 0; i < sizeof named / sizeof named[0]; i++) {
        CFTypeRef want = CFDictionaryGetValue(query, named[i]);
        if (want && !same_bytes(want, CFDictionaryGetValue(item, named[i]))) return false;
    }
    CFTypeRef wantClass = CFDictionaryGetValue(query, kSecAttrKeyClass);
    CFTypeRef haveClass = CFDictionaryGetValue(item, kSecAttrKeyClass);
    if (wantClass && same_bytes(wantClass, kSecAttrKeyClassPrivate) && !same_bytes(haveClass, kSecAttrKeyClassPrivate)) return false;
    return true;
}

static CFMutableArrayRef find_keys(CFDictionaryRef query) {
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(g_items); i++) {
        CFDictionaryRef it = CFArrayGetValueAtIndex(g_items, i);
        if (key_matches(it, query)) CFArrayAppendValue(out, it);
    }
    return out;
}

// The SecKeyRef a kept key stands for; its public half when the query asks for that.
static SecKeyRef key_from_item(CFDictionaryRef item, CFDictionaryRef query) {
    CFTypeRef data = CFDictionaryGetValue(item, kSecValueData);
    CFTypeRef type = CFDictionaryGetValue(item, kSecAttrKeyType);
    CFTypeRef cls = CFDictionaryGetValue(item, kSecAttrKeyClass);
    if (!data || CFGetTypeID(data) != CFDataGetTypeID() || !type || !cls) return NULL;
    const void *k[] = { kSecAttrKeyType, kSecAttrKeyClass };
    const void *v[] = { type, cls };
    CFDictionaryRef attrs = CFDictionaryCreate(kCFAllocatorDefault, k, v, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecKeyRef key = SecKeyCreateWithData(data, attrs, NULL);
    CFRelease(attrs);
    CFTypeRef wantClass = query ? CFDictionaryGetValue(query, kSecAttrKeyClass) : NULL;
    if (key && wantClass && same_bytes(wantClass, kSecAttrKeyClassPublic) && !same_bytes(cls, kSecAttrKeyClassPublic)) {
        SecKeyRef pub = SecKeyCopyPublicKey(key);
        CFRelease(key);
        key = pub;
    }
    return key;
}

// A kept key, shaped the way the query asked: the SecKeyRef, its bytes, a
// persistent ref, or its attributes (with any of the three, if asked).
static CFTypeRef format_key(CFDictionaryRef item, CFDictionaryRef q) {
    bool wantData = flag(q, kSecReturnData), wantAttrs = flag(q, kSecReturnAttributes);
    bool wantRef = flag(q, kSecReturnRef), wantPRef = flag(q, kSecReturnPersistentRef);
    SecKeyRef key = key_from_item(item, q);
    if (!key) return NULL;
    if (wantRef && !wantAttrs && !wantData && !wantPRef) return key;
    CFDataRef bytes = SecKeyCopyExternalRepresentation(key, NULL);
    CFTypeRef out = NULL;
    if (wantData && !wantAttrs && !wantRef && !wantPRef) {
        out = bytes ? CFRetain(bytes) : NULL;
    } else if (wantPRef && !wantAttrs && !wantRef && !wantData) {
        out = persistent_ref(item);
    } else {
        CFMutableDictionaryRef d = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, item);
        CFDictionaryRemoveValue(d, kIdKey);
        CFDictionaryRemoveValue(d, kSecValueData);
        add_defaults(d);
        if (wantData && bytes) CFDictionarySetValue(d, kSecValueData, bytes);
        if (wantRef) CFDictionarySetValue(d, kSecValueRef, key);
        if (wantPRef) { CFDataRef p = persistent_ref(item); if (p) { CFDictionarySetValue(d, kSecValuePersistentRef, p); CFRelease(p); } }
        out = d;
    }
    if (bytes) CFRelease(bytes);
    CFRelease(key);
    return out;
}

// Keeps `key` as an item named by what `named` and `fallback` say about it
// (tag and label; the private-key attributes win over the top level, as in
// SecKeyCreateRandomKey's parameters). Call with g_lock held. False when the
// key will not give its bytes (a real Secure Enclave key never does).
static bool keep_key(SecKeyRef key, CFDictionaryRef named, CFDictionaryRef fallback) {
    CFDataRef bytes = SecKeyCopyExternalRepresentation(key, NULL);
    CFDictionaryRef own = SecKeyCopyAttributes(key);
    if (!bytes || !own) { if (bytes) CFRelease(bytes); if (own) CFRelease(own); return false; }
    CFMutableDictionaryRef item = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(item, kSecClass, kSecClassKey);
    CFDictionarySetValue(item, kSecValueData, bytes);
    CFTypeRef fromKey[] = { kSecAttrKeyType, kSecAttrKeyClass, kSecAttrKeySizeInBits, kSecAttrApplicationLabel };
    for (size_t i = 0; i < sizeof fromKey / sizeof fromKey[0]; i++) {
        CFTypeRef v = CFDictionaryGetValue(own, fromKey[i]);
        if (v && plist_value(v)) CFDictionarySetValue(item, fromKey[i], v);
    }
    CFTypeRef fromCaller[] = { kSecAttrApplicationTag, kSecAttrLabel };
    for (size_t i = 0; i < sizeof fromCaller / sizeof fromCaller[0]; i++) {
        CFTypeRef v = named ? CFDictionaryGetValue(named, fromCaller[i]) : NULL;
        if (!v && fallback) v = CFDictionaryGetValue(fallback, fromCaller[i]);
        if (v && plist_value(v)) CFDictionarySetValue(item, fromCaller[i], v);
    }
    CFDictionarySetValue(item, kSecAttrAccessGroup, access_group());
    CFDateRef now = CFDateCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent());
    CFDictionarySetValue(item, kSecAttrCreationDate, now);
    CFDictionarySetValue(item, kSecAttrModificationDate, now);
    CFRelease(now);
    CFUUIDRef uuid = CFUUIDCreate(kCFAllocatorDefault);
    CFStringRef id = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFDictionarySetValue(item, kIdKey, id); CFRelease(id); CFRelease(uuid);
    CFArrayAppendValue(g_items, item);
    save_items();
    CFRelease(item); CFRelease(own); CFRelease(bytes);
    return true;
}

static SecKeyRef ipa_SecKeyCreateRandomKey(CFDictionaryRef parameters, CFErrorRef *error) {
    CFErrorRef why = NULL;
    SecKeyRef key = g_real.keygen(parameters, &why);
    if (key || !parameters || !why || CFErrorGetCode(why) != errSecMissingEntitlement) {
        if (error) *error = why; else if (why) CFRelease(why);
        return key;
    }
    // The same key in memory: its type and size, and nothing that makes it a
    // keychain item or puts it in the Secure Enclave.
    CFMutableDictionaryRef plain = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFTypeRef keep[] = { kSecAttrKeyType, kSecAttrKeySizeInBits };
    for (size_t i = 0; i < sizeof keep / sizeof keep[0]; i++) {
        CFTypeRef v = CFDictionaryGetValue(parameters, keep[i]);
        if (v) CFDictionarySetValue(plain, keep[i], v);
    }
    key = g_real.keygen(plain, NULL);
    CFRelease(plain);
    if (!key) {
        if (error) *error = why; else CFRelease(why);
        return NULL;
    }
    CFTypeRef priv = CFDictionaryGetValue(parameters, kSecPrivateKeyAttrs);
    CFDictionaryRef named = (priv && CFGetTypeID(priv) == CFDictionaryGetTypeID()) ? priv : NULL;
    bool permanent = truthy(parameters, kSecAttrIsPermanent) || truthy(named, kSecAttrIsPermanent);
    bool kept = false;
    if (permanent) {
        pthread_mutex_lock(&g_lock);
        load_items();
        kept = keep_key(key, named, parameters);
        pthread_mutex_unlock(&g_lock);
    }
    log_call("keygen", parameters, "refused by the keychain -> plain key, %s", permanent ? (kept ? "kept" : "not kept") : "in memory");
    CFRelease(why);
    if (error) *error = NULL;
    return key;
}

// ── The four entry points ───────────────────────────────────────────────────

// A key query, answered from the keys kept here. False when none matches:
// the real keychain answers then, as it always did.
static bool copy_kept_key(CFDictionaryRef query, CFTypeRef *result) {
    pthread_mutex_lock(&g_lock);
    load_items();
    CFMutableArrayRef hits = find_keys(query);
    CFIndex count = CFArrayGetCount(hits);
    if (count > 0) log_call("copy ", query, "-> %ld kept key(s)", (long)count);
    if (count > 0 && result) {
        *result = NULL;
        CFTypeRef limit = CFDictionaryGetValue(query, kSecMatchLimit);
        if (limit && CFEqual(limit, kSecMatchLimitAll)) {
            CFMutableArrayRef arr = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
            for (CFIndex i = 0; i < count; i++) {
                CFTypeRef f = format_key(CFArrayGetValueAtIndex(hits, i), query);
                if (f) { CFArrayAppendValue(arr, f); CFRelease(f); }
            }
            *result = arr;
        } else {
            *result = format_key(CFArrayGetValueAtIndex(hits, 0), query);
        }
    }
    CFRelease(hits);
    pthread_mutex_unlock(&g_lock);
    // A kept key whose bytes no longer make a key answers nothing: the real
    // keychain's "not found" is truer than success with no key.
    if (count > 0 && result && !*result) return false;
    return count > 0;
}

static OSStatus ipa_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    if (is_key_class(query) && copy_kept_key(query, result)) return errSecSuccess;
    if (!query || !is_password_class(query)) return g_real.copy(query, result);
    pthread_mutex_lock(&g_lock);
    load_items();
    CFMutableArrayRef hits = find_matches(query);
    if (log_enabled()) {
        char keys[512];
        keys_of(query, keys, sizeof keys);
        log_call("copy ", query, "keys=%s -> %ld match(es)", keys, (long)CFArrayGetCount(hits));
    }
    OSStatus rc = errSecItemNotFound;
    if (CFArrayGetCount(hits) > 0) {
        rc = errSecSuccess;
        if (result) {
            CFTypeRef limit = CFDictionaryGetValue(query, kSecMatchLimit);
            if (limit && CFEqual(limit, kSecMatchLimitAll)) {
                CFMutableArrayRef arr = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
                for (CFIndex i = 0; i < CFArrayGetCount(hits); i++) {
                    CFTypeRef f = format_item(CFArrayGetValueAtIndex(hits, i), query);
                    if (f) { CFArrayAppendValue(arr, f); CFRelease(f); }
                }
                *result = arr;
            } else {
                *result = format_item(CFArrayGetValueAtIndex(hits, 0), query);
            }
        }
    }
    CFRelease(hits);
    pthread_mutex_unlock(&g_lock);
    return rc;
}

static OSStatus ipa_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    if (is_key_class(attributes)) {
        // A key made in memory and then stored by its ref: kept here when the
        // real keychain refuses it for the missing entitlement.
        OSStatus rc = g_real.add(attributes, result);
        CFTypeRef ref = CFDictionaryGetValue(attributes, kSecValueRef);
        if (rc != errSecMissingEntitlement || !ref || CFGetTypeID(ref) != SecKeyGetTypeID()) return rc;
        pthread_mutex_lock(&g_lock);
        load_items();
        bool kept = keep_key((SecKeyRef)ref, attributes, NULL);
        CFDictionaryRef item = kept ? CFArrayGetValueAtIndex(g_items, CFArrayGetCount(g_items) - 1) : NULL;
        if (item && result) *result = format_key(item, attributes);
        log_call("add  ", attributes, "key refused by the keychain -> %s", kept ? "kept" : "not kept");
        pthread_mutex_unlock(&g_lock);
        return kept ? errSecSuccess : rc;
    }
    if (!attributes || !is_password_class(attributes)) return g_real.add(attributes, result);
    pthread_mutex_lock(&g_lock);
    load_items();
    CFMutableDictionaryRef item = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionaryApplyFunction(attributes, copy_stored, item);   // attributes and secret, not the request flags
    CFDictionarySetValue(item, kSecClass, item_class(attributes));
    CFTypeRef given = CFDictionaryGetValue(attributes, kSecAttrAccessGroup);
    CFDictionarySetValue(item, kSecAttrAccessGroup,
        (given && CFGetTypeID(given) == CFStringGetTypeID()) ? given : (CFTypeRef)access_group());
    OSStatus rc = errSecSuccess;
    for (CFIndex i = 0; i < CFArrayGetCount(g_items); i++)
        if (same_primary(CFArrayGetValueAtIndex(g_items, i), item)) { rc = errSecDuplicateItem; break; }
    log_call("add  ", attributes, "data=%s -> %s",
             CFDictionaryGetValue(attributes, kSecValueData) ? "yes" : "no", rc == errSecSuccess ? "ok" : "dup");
    if (rc == errSecSuccess) {
        CFDateRef now = CFDateCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent());
        CFDictionarySetValue(item, kSecAttrCreationDate, now);
        CFDictionarySetValue(item, kSecAttrModificationDate, now);
        CFRelease(now);
        CFUUIDRef uuid = CFUUIDCreate(kCFAllocatorDefault);
        CFStringRef id = CFUUIDCreateString(kCFAllocatorDefault, uuid);
        CFDictionarySetValue(item, kIdKey, id); CFRelease(id); CFRelease(uuid);
        CFArrayAppendValue(g_items, item);
        save_items();
        if (result) *result = format_item(item, attributes);
    }
    CFRelease(item);
    pthread_mutex_unlock(&g_lock);
    return rc;
}

static OSStatus ipa_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef update) {
    if (is_key_class(query) && update) {
        // Only a kept key's names can change here; anything else is the real keychain's.
        pthread_mutex_lock(&g_lock);
        load_items();
        CFMutableArrayRef hits = find_keys(query);
        CFIndex count = CFArrayGetCount(hits);
        CFTypeRef names[] = { kSecAttrApplicationTag, kSecAttrLabel };
        for (CFIndex i = 0; i < count; i++) {
            CFMutableDictionaryRef it = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(hits, i);
            for (size_t n = 0; n < sizeof names / sizeof names[0]; n++) {
                CFTypeRef v = CFDictionaryGetValue(update, names[n]);
                if (v && plist_value(v)) CFDictionarySetValue(it, names[n], v);
            }
        }
        if (count > 0) save_items();
        CFRelease(hits);
        pthread_mutex_unlock(&g_lock);
        if (count > 0) return errSecSuccess;
    }
    if (!query || !update || !is_password_class(query)) return g_real.update(query, update);
    pthread_mutex_lock(&g_lock);
    load_items();
    CFMutableArrayRef hits = find_matches(query);
    log_call("update", query, "-> %ld match(es)", (long)CFArrayGetCount(hits));
    OSStatus rc = errSecItemNotFound;
    if (CFArrayGetCount(hits) > 0) {
        CFDateRef now = CFDateCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent());
        for (CFIndex i = 0; i < CFArrayGetCount(hits); i++) {
            CFMutableDictionaryRef it = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(hits, i);
            CFDictionaryApplyFunction(update, copy_stored, it);
            CFDictionarySetValue(it, kSecAttrModificationDate, now);
        }
        CFRelease(now);
        save_items();
        rc = errSecSuccess;
    }
    CFRelease(hits);
    pthread_mutex_unlock(&g_lock);
    return rc;
}

static OSStatus ipa_SecItemDelete(CFDictionaryRef query) {
    if (is_key_class(query)) {
        // Kept keys go here, and the real keychain is asked as well: an app
        // clearing its keys means both.
        pthread_mutex_lock(&g_lock);
        load_items();
        bool removed = false;
        for (CFIndex i = CFArrayGetCount(g_items) - 1; i >= 0; i--) {
            if (key_matches(CFArrayGetValueAtIndex(g_items, i), query)) { CFArrayRemoveValueAtIndex(g_items, i); removed = true; }
        }
        if (removed) { save_items(); log_call("delete", query, "-> kept key(s) removed"); }
        pthread_mutex_unlock(&g_lock);
        OSStatus rc = g_real.del(query);
        return removed ? errSecSuccess : rc;
    }
    if (!query || !is_password_class(query)) return g_real.del(query);
    pthread_mutex_lock(&g_lock);
    load_items();
    OSStatus rc = errSecItemNotFound;
    for (CFIndex i = CFArrayGetCount(g_items) - 1; i >= 0; i--) {
        if (item_matches(CFArrayGetValueAtIndex(g_items, i), query)) { CFArrayRemoveValueAtIndex(g_items, i); rc = errSecSuccess; }
    }
    log_call("delete", query, "-> %s", rc == errSecSuccess ? "ok" : "none");
    if (rc == errSecSuccess) save_items();
    pthread_mutex_unlock(&g_lock);
    return rc;
}

DYLD_INTERPOSE(ipa_SecItemCopyMatching, SecItemCopyMatching)
DYLD_INTERPOSE(ipa_SecItemAdd, SecItemAdd)
DYLD_INTERPOSE(ipa_SecItemUpdate, SecItemUpdate)
DYLD_INTERPOSE(ipa_SecItemDelete, SecItemDelete)
DYLD_INTERPOSE(ipa_SecKeyCreateRandomKey, SecKeyCreateRandomKey)
