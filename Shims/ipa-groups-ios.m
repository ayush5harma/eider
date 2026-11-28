// App-group containers and preferences for an app re-signed on iOS with a
// profile that cannot grant its app groups (the iOS counterpart of
// ipa-groups.m, which does the same for iOS apps run on macOS).
//
// Why: a wildcard development profile (TEAM.*) carries no
// com.apple.security.application-groups, and a profile for another team's
// group cannot be had at all, so the re-signed app is signed without its
// groups. -[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]
// then answers nil, and apps that use the answer unchecked die at launch:
// iSH 1.3.3 signed with the owner's wildcard development profile stopped
// with EXC_BREAKPOINT at launch (measured 2026-11-28, iPhone 17
// Pro, iOS 27).
//
// What: when the original answers nil for a plain group id, the answer is a
// folder inside the app's OWN container,
// <home>/Library/Group Containers/<group>, created on first use. A group the
// signature does grant keeps the real container. The app keeps one private
// copy of each group's data; nothing is shared with any other app, and each
// extension (a separate process with its own container) gets its own copy.
//
// Apps also read their group ids from their own signature, which no longer
// lists them. With only the container redirect in place iSH still passed a
// nil group and threw "createDirectoryAtURL: URL is nil" (measured the same
// day): it looks for a __TEXT,__entitlements section (what the simulator's
// linker writes) and otherwise parses its own code signature in memory. So
// the groups EiderSign recorded under EiderAppGroups in the bundle's
// Info.plist (the ones the original signature declared) are also the answer
// to that section request, merged into the signed entitlements, and to
// SecTaskCopyValueForEntitlement for com.apple.security.application-groups,
// the other way to ask. With all three in place iSH 1.3.3 launched, stayed
// running and unpacked its root file system into
// Library/Group Containers/group.app.ish.iSH of its own container.
//
// The group's preferences follow: NSUserDefaults suites and the
// CFPreferences functions that take an application id are renamed
// "ipagroups.<group>" for every group the container call had to redirect, so
// cfprefsd stores them as an ordinary suite in the app's own container
// rather than binding them to a group container the process has no right to.
//
// Built by the EiderGroups target of Apps/EiderMobile (project.yml) and
// injected by EiderSign when "Redirect App Groups" is on (docs/IOS.md).

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <string.h>

static NSURL *(*original_container_url)(id, SEL, NSString *);
static NSString *own_group_containers;     // <home>/Library/Group Containers
static NSMutableSet<NSString *> *created;  // groups whose folder exists already
static NSMutableSet<NSString *> *redirected;
static NSMutableSet<NSString *> *granted;

static BOOL is_plain_group_id(NSString *group) {
    if (![group isKindOfClass:[NSString class]]) return NO;
    if (group.length == 0 || group.length > 255) return NO;
    if ([group hasPrefix:@"."] || [group containsString:@"/"]) return NO;
    return YES;
}

static NSString *own_group_path(NSString *group) {
    NSString *path = [own_group_containers stringByAppendingPathComponent:group];
    @synchronized (created) {
        if (![created containsObject:group]) {
            NSError *error = nil;
            if (![[NSFileManager defaultManager] createDirectoryAtPath:path
                                           withIntermediateDirectories:YES
                                                            attributes:nil
                                                                 error:&error]) {
                NSLog(@"ipagroups: could not create %@: %@", path, error);
                return nil;
            }
            [created addObject:group];
        }
    }
    return path;
}

// Whether the signature lacks the group, asked once per group: the original
// call answers nil exactly then.
static BOOL needs_redirect(NSString *group) {
    if (!is_plain_group_id(group)) return NO;
    @synchronized (redirected) {
        if ([redirected containsObject:group]) return YES;
        if ([granted containsObject:group]) return NO;
    }
    NSURL *answer = original_container_url([NSFileManager defaultManager],
                                           @selector(containerURLForSecurityApplicationGroupIdentifier:), group);
    @synchronized (redirected) {
        [(answer == nil ? redirected : granted) addObject:group];
    }
    return answer == nil;
}

static NSURL *own_container_url(id self, SEL _cmd, NSString *group) {
    NSURL *answer = original_container_url(self, _cmd, group);
    if (answer != nil || !is_plain_group_id(group)) return answer;
    @synchronized (redirected) { [redirected addObject:group]; }
    NSString *path = own_group_path(group);
    return path ? [NSURL fileURLWithPath:path isDirectory:YES] : nil;
}

// ── The groups entitlement ──────────────────────────────────────────────────

// SecTask is in the iOS Security framework's exports but not its headers.
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static CFStringRef const kGroupsEntitlement = CFSTR("com.apple.security.application-groups");
static NSString *const kGroupsInfoKey = @"EiderAppGroups"; // EiderSign's Signer.appGroupsInfoKey

static NSArray<NSString *> *recorded_groups(void) {
    static NSArray<NSString *> *groups;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id value = [NSBundle.mainBundle objectForInfoDictionaryKey:kGroupsInfoKey];
        NSMutableArray<NSString *> *out = [NSMutableArray array];
        if ([value isKindOfClass:[NSArray class]]) {
            for (id group in value) if (is_plain_group_id(group)) [out addObject:group];
        }
        groups = [out copy];
    });
    return groups;
}

static CFTypeRef groups_copy_entitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error) {
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, entitlement, error);
    if (value != NULL || entitlement == NULL || !CFEqual(entitlement, kGroupsEntitlement)) return value;
    NSArray<NSString *> *groups = recorded_groups();
    if (groups.count == 0) return NULL;
    if (error && *error) { CFRelease(*error); *error = NULL; }
    return CFBridgingRetain(groups);
}

// The other way apps read their entitlements: the __TEXT,__entitlements
// section the simulator's linker writes, then their own code signature in
// memory. iSH does exactly that (it imports getsectiondata and nothing from
// SecTask), so for the main image, when the section is absent, the answer is
// a section holding the signed entitlements plus the recorded groups.

static NSDictionary *signed_entitlements(const struct mach_header_64 *header) {
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const struct segment_command_64 *text = NULL, *linkedit = NULL;
    const struct linkedit_data_command *signature = NULL;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if (strcmp(segment->segname, SEG_TEXT) == 0) text = segment;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
        } else if (command->cmd == LC_CODE_SIGNATURE) {
            signature = (const struct linkedit_data_command *)command;
        }
        cursor += command->cmdsize;
    }
    if (text == NULL || linkedit == NULL || signature == NULL) return nil;
    if (signature->dataoff < linkedit->fileoff) return nil;
    const uint8_t *blob = (const uint8_t *)header + (linkedit->vmaddr - text->vmaddr)
        + (signature->dataoff - linkedit->fileoff);
    if (OSSwapBigToHostInt32(*(const uint32_t *)blob) != 0xfade0cc0) return nil; // embedded signature
    uint32_t count = OSSwapBigToHostInt32(*(const uint32_t *)(blob + 8));
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t *index = (const uint32_t *)(blob + 12 + 8 * i);
        if (OSSwapBigToHostInt32(index[0]) != 5) continue; // the entitlements slot
        const uint8_t *entry = blob + OSSwapBigToHostInt32(index[1]);
        if (OSSwapBigToHostInt32(*(const uint32_t *)entry) != 0xfade7171) return nil;
        uint32_t length = OSSwapBigToHostInt32(*(const uint32_t *)(entry + 4));
        if (length < 8 || length > signature->datasize) return nil;
        NSData *xml = [NSData dataWithBytes:entry + 8 length:length - 8];
        id plist = [NSPropertyListSerialization propertyListWithData:xml options:0 format:NULL error:NULL];
        return [plist isKindOfClass:[NSDictionary class]] ? plist : nil;
    }
    return nil;
}

extern uint8_t *getsectiondata(const struct mach_header_64 *mhp, const char *segname,
                               const char *sectname, unsigned long *size);

static uint8_t *groups_getsectiondata(const struct mach_header_64 *mhp, const char *segname,
                                      const char *sectname, unsigned long *size) {
    uint8_t *data = getsectiondata(mhp, segname, sectname, size);
    if (data != NULL || mhp == NULL || segname == NULL || sectname == NULL) return data;
    if (strcmp(segname, "__TEXT") != 0 || strcmp(sectname, "__entitlements") != 0) return data;
    if ((const void *)mhp != (const void *)_dyld_get_image_header(0)) return data;
    static NSData *section;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *groups = recorded_groups();
        if (groups.count == 0) return;
        NSMutableDictionary *entitlements = [NSMutableDictionary dictionaryWithDictionary:signed_entitlements(mhp) ?: @{}];
        entitlements[(__bridge NSString *)kGroupsEntitlement] = groups;
        section = [NSPropertyListSerialization dataWithPropertyList:entitlements
                                                             format:NSPropertyListXMLFormat_v1_0
                                                            options:0
                                                              error:NULL];
    });
    if (section == nil) return data;
    if (size) *size = section.length;
    return (uint8_t *)section.bytes;
}

// ── Preferences ─────────────────────────────────────────────────────────────

static NSString *const kPrefsPrefix = @"ipagroups.";

static NSString *prefs_domain(NSString *name) {
    if (![name hasPrefix:@"group."] || !needs_redirect(name)) return name;
    return [kPrefsPrefix stringByAppendingString:name];
}

static CFStringRef cf_domain(CFStringRef app) {
    if (app == NULL || CFGetTypeID(app) != CFStringGetTypeID()) return app;
    return (__bridge CFStringRef)prefs_domain((__bridge NSString *)app);
}

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = \
    { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

static CFPropertyListRef groups_copy_app_value(CFStringRef key, CFStringRef app) {
    return CFPreferencesCopyAppValue(key, cf_domain(app));
}
DYLD_INTERPOSE(groups_copy_app_value, CFPreferencesCopyAppValue)

static void groups_set_app_value(CFStringRef key, CFPropertyListRef value, CFStringRef app) {
    CFPreferencesSetAppValue(key, value, cf_domain(app));
}
DYLD_INTERPOSE(groups_set_app_value, CFPreferencesSetAppValue)

static Boolean groups_app_synchronize(CFStringRef app) {
    return CFPreferencesAppSynchronize(cf_domain(app));
}
DYLD_INTERPOSE(groups_app_synchronize, CFPreferencesAppSynchronize)

static Boolean groups_get_app_boolean(CFStringRef key, CFStringRef app, Boolean *valid) {
    return CFPreferencesGetAppBooleanValue(key, cf_domain(app), valid);
}
DYLD_INTERPOSE(groups_get_app_boolean, CFPreferencesGetAppBooleanValue)

static CFIndex groups_get_app_integer(CFStringRef key, CFStringRef app, Boolean *valid) {
    return CFPreferencesGetAppIntegerValue(key, cf_domain(app), valid);
}
DYLD_INTERPOSE(groups_get_app_integer, CFPreferencesGetAppIntegerValue)

static CFPropertyListRef groups_copy_value(CFStringRef key, CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesCopyValue(key, cf_domain(app), user, host);
}
DYLD_INTERPOSE(groups_copy_value, CFPreferencesCopyValue)

static void groups_set_value(CFStringRef key, CFPropertyListRef value, CFStringRef app, CFStringRef user, CFStringRef host) {
    CFPreferencesSetValue(key, value, cf_domain(app), user, host);
}
DYLD_INTERPOSE(groups_set_value, CFPreferencesSetValue)

static Boolean groups_synchronize(CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesSynchronize(cf_domain(app), user, host);
}
DYLD_INTERPOSE(groups_synchronize, CFPreferencesSynchronize)

static CFArrayRef groups_copy_key_list(CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesCopyKeyList(cf_domain(app), user, host);
}
DYLD_INTERPOSE(groups_copy_key_list, CFPreferencesCopyKeyList)
DYLD_INTERPOSE(groups_copy_entitlement, SecTaskCopyValueForEntitlement)
DYLD_INTERPOSE(groups_getsectiondata, getsectiondata)

// NSUserDefaults calls CoreFoundation's internals, not the functions above.
typedef id (*suite_init_fn)(id, SEL, NSString *);
typedef void (*suite_fn)(id, SEL, NSString *);
typedef NSDictionary *(*domain_get_fn)(id, SEL, NSString *);
typedef void (*domain_set_fn)(id, SEL, NSDictionary *, NSString *);
static suite_init_fn original_init_suite;
static suite_fn original_add_suite, original_remove_suite, original_remove_domain;
static domain_get_fn original_get_domain;
static domain_set_fn original_set_domain;

static id groups_init_suite(id self, SEL _cmd, NSString *suite) {
    return original_init_suite(self, _cmd, prefs_domain(suite));
}
static void groups_add_suite_named(id self, SEL _cmd, NSString *suite) {
    original_add_suite(self, _cmd, prefs_domain(suite));
}
static void groups_remove_suite_named(id self, SEL _cmd, NSString *suite) {
    original_remove_suite(self, _cmd, prefs_domain(suite));
}
static NSDictionary *groups_persistent_domain(id self, SEL _cmd, NSString *name) {
    return original_get_domain(self, _cmd, prefs_domain(name));
}
static void groups_set_persistent_domain(id self, SEL _cmd, NSDictionary *domain, NSString *name) {
    original_set_domain(self, _cmd, domain, prefs_domain(name));
}
static void groups_remove_persistent_domain(id self, SEL _cmd, NSString *name) {
    original_remove_domain(self, _cmd, prefs_domain(name));
}

static IMP swap(Class c, SEL sel, IMP replacement) {
    Method m = class_getInstanceMethod(c, sel);
    if (m == NULL) {
        NSLog(@"ipagroups: %@ has no %@", c, NSStringFromSelector(sel));
        return NULL;
    }
    return method_setImplementation(m, replacement);
}

__attribute__((constructor)) static void ipagroups_install(void) {
    Method m = class_getInstanceMethod([NSFileManager class],
                                       @selector(containerURLForSecurityApplicationGroupIdentifier:));
    if (m == NULL) {
        NSLog(@"ipagroups: NSFileManager has no containerURLForSecurityApplicationGroupIdentifier:");
        return;
    }
    own_group_containers = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Group Containers"];
    created = [NSMutableSet set];
    redirected = [NSMutableSet set];
    granted = [NSMutableSet set];
    original_container_url = (NSURL *(*)(id, SEL, NSString *))method_setImplementation(m, (IMP)own_container_url);

    Class d = [NSUserDefaults class];
    original_init_suite = (suite_init_fn)swap(d, @selector(initWithSuiteName:), (IMP)groups_init_suite);
    original_add_suite = (suite_fn)swap(d, @selector(addSuiteNamed:), (IMP)groups_add_suite_named);
    original_remove_suite = (suite_fn)swap(d, @selector(removeSuiteNamed:), (IMP)groups_remove_suite_named);
    original_get_domain = (domain_get_fn)swap(d, @selector(persistentDomainForName:), (IMP)groups_persistent_domain);
    original_set_domain = (domain_set_fn)swap(d, @selector(setPersistentDomain:forName:), (IMP)groups_set_persistent_domain);
    original_remove_domain = (suite_fn)swap(d, @selector(removePersistentDomainForName:), (IMP)groups_remove_persistent_domain);
}
