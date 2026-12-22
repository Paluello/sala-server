// Solo per le prove su GitHub: quelle macchine non hanno una scheda video per OpenGL e VLC, che la pretende,
// non mostra niente. Caricata con DYLD_INSERT_LIBRARIES, fa accettare a VLC il disegno fatto dal processore.
#include <OpenGL/OpenGL.h>
#include <stdio.h>

static CGLError choose(const CGLPixelFormatAttribute *wanted, CGLPixelFormatObj *format, GLint *count) {
    CGLPixelFormatAttribute kept[64];
    int n = 0;
    for (; *wanted && n < 60; wanted++) {
        if (*wanted == kCGLPFAAccelerated || *wanted == kCGLPFANoRecovery) continue;
        kept[n++] = *wanted;
        if (*wanted == kCGLPFAColorSize || *wanted == kCGLPFAAlphaSize || *wanted == kCGLPFADepthSize || *wanted == kCGLPFAOpenGLProfile
            || *wanted == kCGLPFARendererID || *wanted == kCGLPFADisplayMask || *wanted == kCGLPFAStencilSize) kept[n++] = *++wanted;
    }
    kept[n] = 0;
    CGLError error = CGLChoosePixelFormat(kept, format, count);
    fprintf(stderr, "OpenGL di prova: errore %d, formati %d\n", error, *count);
    return error;
}

__attribute__((used, section("__DATA,__interpose")))
static struct { const void *mine, *theirs; } swap[] = { { (const void *)choose, (const void *)CGLChoosePixelFormat } };
