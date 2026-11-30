// Asks the keychain for what a tweak's licence login asks for (Watusi,
// WhatsApp 26.46.74, measured 2026-12-01): look a device key up by tag, make
// one in the Secure Enclave, and when that fails make a plain permanent one.
// Run by Scripts/probes/keychain-keys/run.sh, with and without the shim, and a
// second time on the same store to see what survives a relaunch.
//
// Usage: probe create | read | add | delete     (one line per step on stdout)

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>

static CFDataRef tag(const char *s) { return CFDataCreate(NULL, (const UInt8 *)s, (CFIndex)strlen(s)); }

static long code(CFErrorRef e) { long c = e ? (long)CFErrorGetCode(e) : 0; if (e) CFRelease(e); return c; }

static void hex(const char *name, CFDataRef d) {
    printf("%s=", name);
    if (!d) { printf("none\n"); return; }
    const UInt8 *p = CFDataGetBytePtr(d);
    for (CFIndex i = 0; i < CFDataGetLength(d) && i < 8; i++) printf("%02x", p[i]);
    printf("\n");
}

static CFDictionaryRef dict(const void **k, const void **v, int n) {
    return CFDictionaryCreate(NULL, k, v, n, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static SecKeyRef lookup(CFDataRef t, CFTypeRef keyClass, OSStatus *status) {
    const void *k[6] = { kSecClass, kSecAttrApplicationTag, kSecAttrKeyType, kSecReturnRef, kSecAttrKeyClass };
    const void *v[6] = { kSecClassKey, t, kSecAttrKeyTypeECSECPrimeRandom, kCFBooleanTrue, keyClass };
    CFDictionaryRef q = dict(k, v, keyClass ? 5 : 4);
    CFTypeRef out = NULL;
    *status = SecItemCopyMatching(q, &out);
    CFRelease(q);
    return (SecKeyRef)out;
}

static void public_of(const char *name, SecKeyRef key) {
    SecKeyRef pub = key ? SecKeyCopyPublicKey(key) : NULL;
    CFDataRef d = pub ? SecKeyCopyExternalRepresentation(pub, NULL) : NULL;
    hex(name, d);
    if (d) CFRelease(d);
    if (pub) CFRelease(pub);
}

// Signs with one key and verifies with another's public half: the same key or not.
static int same_key(SecKeyRef signer, SecKeyRef verifier) {
    if (!signer || !verifier) return 0;
    CFDataRef msg = tag("eider keychain probe");
    CFDataRef sig = SecKeyCreateSignature(signer, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msg, NULL);
    SecKeyRef pub = SecKeyCopyPublicKey(verifier);
    if (!pub) pub = (SecKeyRef)CFRetain(verifier);     // it was a public key already
    int ok = sig && SecKeyVerifySignature(pub, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msg, sig, NULL);
    if (sig) CFRelease(sig);
    CFRelease(pub); CFRelease(msg);
    return ok;
}

static SecKeyRef make(CFDataRef t, int enclave, int permanent, long *err) {
    int bits = 256;
    CFNumberRef size = CFNumberCreate(NULL, kCFNumberIntType, &bits);
    SecAccessControlRef access = SecAccessControlCreateWithFlags(NULL, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        enclave ? kSecAccessControlPrivateKeyUsage : 0, NULL);
    const void *pk[3] = { kSecAttrIsPermanent, kSecAttrApplicationTag, kSecAttrAccessControl };
    const void *pv[3] = { permanent ? kCFBooleanTrue : kCFBooleanFalse, t, access };
    CFDictionaryRef priv = dict(pk, pv, access ? 3 : 2);
    const void *k[4] = { kSecAttrKeyType, kSecAttrKeySizeInBits, kSecPrivateKeyAttrs, kSecAttrTokenID };
    const void *v[4] = { kSecAttrKeyTypeECSECPrimeRandom, size, priv, kSecAttrTokenIDSecureEnclave };
    CFDictionaryRef params = dict(k, v, enclave ? 4 : 3);
    CFErrorRef e = NULL;
    SecKeyRef key = SecKeyCreateRandomKey(params, &e);
    *err = code(e);
    CFRelease(params); CFRelease(priv); CFRelease(size);
    if (access) CFRelease(access);
    return key;
}

int main(int argc, char **argv) {
    const char *step = argc > 1 ? argv[1] : "create";
    CFDataRef t = tag("dev.eider.probe.device-key");
    OSStatus st = 0;
    long err = 0;

    if (!strcmp(step, "create")) {
        SecKeyRef had = lookup(t, NULL, &st);
        printf("before found=%d status=%d\n", had != NULL, (int)st);
        SecKeyRef key = make(t, 1, 1, &err);
        printf("enclave made=%d error=%ld\n", key != NULL, err);
        if (!key) { key = make(t, 0, 1, &err); printf("plain made=%d error=%ld\n", key != NULL, err); }
        public_of("public", key);
        SecKeyRef again = lookup(t, NULL, &st);
        printf("after found=%d status=%d same=%d\n", again != NULL, (int)st, same_key(key, again));
        SecKeyRef pub = lookup(t, kSecAttrKeyClassPublic, &st);
        printf("public-lookup found=%d status=%d verifies=%d\n", pub != NULL, (int)st, same_key(key, pub));
    } else if (!strcmp(step, "read")) {
        SecKeyRef key = lookup(t, NULL, &st);
        printf("read found=%d status=%d signs=%d\n", key != NULL, (int)st, same_key(key, key));
        public_of("public", key);
        const void *k[4] = { kSecClass, kSecAttrApplicationTag, kSecReturnAttributes, kSecReturnRef };
        const void *v[4] = { kSecClassKey, t, kCFBooleanTrue, kCFBooleanTrue };
        CFDictionaryRef q = dict(k, v, 4);
        CFTypeRef out = NULL;
        st = SecItemCopyMatching(q, &out);
        int isDict = out && CFGetTypeID(out) == CFDictionaryGetTypeID();
        CFTypeRef ref = isDict ? CFDictionaryGetValue(out, kSecValueRef) : NULL;
        CFTypeRef gotTag = isDict ? CFDictionaryGetValue(out, kSecAttrApplicationTag) : NULL;
        printf("attributes status=%d dictionary=%d ref=%d tag=%d\n", (int)st, isDict,
               ref && CFGetTypeID(ref) == SecKeyGetTypeID(), gotTag && CFEqual(gotTag, t));
    } else if (!strcmp(step, "add")) {
        // The other common shape: make a key in memory, then store its ref.
        CFDataRef t2 = tag("dev.eider.probe.added-key");
        SecKeyRef key = make(t2, 0, 0, &err);
        const void *k[3] = { kSecClass, kSecAttrApplicationTag, kSecValueRef };
        const void *v[3] = { kSecClassKey, t2, key };
        CFDictionaryRef a = dict(k, v, 3);
        st = SecItemAdd(a, NULL);
        OSStatus found = 0;
        SecKeyRef back = lookup(t2, NULL, &found);
        printf("add made=%d status=%d found=%d same=%d\n", key != NULL, (int)st, back != NULL, same_key(key, back));
    } else if (!strcmp(step, "delete")) {
        const void *k[2] = { kSecClass, kSecAttrApplicationTag };
        const void *v[2] = { kSecClassKey, t };
        CFDictionaryRef q = dict(k, v, 2);
        st = SecItemDelete(q);
        OSStatus after = 0;
        SecKeyRef key = lookup(t, NULL, &after);
        printf("delete status=%d found=%d after=%d\n", (int)st, key != NULL, (int)after);
    }
    return 0;
}
