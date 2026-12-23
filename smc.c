// Legge i sensori di temperatura del Mac (AppleSMC), solo lettura. CPU: Tp (centrali dei core), GPU: Tg, SSD: TH0.
#include <IOKit/IOKitLib.h>
#include <string.h>
#include "smc.h"
typedef struct { unsigned key; struct { unsigned char a, b, c, d; unsigned short e; } vers; struct { unsigned short v, l; unsigned c, g, m; } pl;
    struct { unsigned size, type; unsigned char attr; } info; unsigned char res, status, data8; unsigned data32; unsigned char b[32]; } K;
static io_connect_t c;
static struct { unsigned k[80], d[80]; int n; } g[3];
static int chiama(K *i, K *o) { size_t s = sizeof(K); return IOConnectCallStructMethod(c, 2, i, sizeof(K), o, &s); }
static int leggi(unsigned key, unsigned size, float *f) { K i = {0}, o = {0}; i.key = key; i.info.size = size; i.data8 = 5; if (chiama(&i, &o) || o.res) return 0; memcpy(f, o.b, 4); return 1; }
static void prova(int q, unsigned key) {
    if (g[q].n >= 80) return;
    K i = {0}, o = {0}; i.key = key; i.data8 = 9;
    if (chiama(&i, &o) || o.res || o.info.type != 'flt ' || o.info.size != 4) return;
    g[q].k[g[q].n] = key; g[q].d[g[q].n++] = o.info.size;
}
static void trova(void) {
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!s) return;
    int no = IOServiceOpen(s, mach_task_self(), 0, &c); IOObjectRelease(s); if (no) { c = 0; return; }
    const char *n = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    for (int a = 0; a < 3; a++) for (int b = 0; b < 62; b++) {
        if ((a * 62 + b) % 4 == 1) prova(0, 'T' << 24 | 'p' << 16 | n[a] << 8 | n[b]);
        prova(1, 'T' << 24 | 'g' << 16 | n[a] << 8 | n[b]);
    }
    prova(2, 'TH0a'); prova(2, 'TH0b'); prova(2, 'TH0x');
}
float temperatura(int q) {
    static int fatto = 0; if (!fatto) { fatto = 1; trova(); }
    float t = 0; int n = 0;
    for (int k = 0; k < g[q].n; k++) { float f; if (leggi(g[q].k[k], g[q].d[k], &f) && f > 5 && f < 130) { t += f; n++; } }
    return n ? t / n : 0;
}
