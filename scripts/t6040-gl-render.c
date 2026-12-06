/* Offscreen GLES draw/readback on an explicit Asahi render node or software EGL.
 * Usage: t6040-gl-render --seconds 1..600 (--render-node /dev/dri/renderD... | --software)
 * No KMS, window system, rig access or persistent writes. */
#define _POSIX_C_SOURCE 200809L
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <gbm.h>
#include <ctype.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <time.h>
#include <unistd.h>

#define SIDE 64
static void fail(const char *s) { fprintf(stderr, "%s\n", s); exit(1); }
static uint64_t now_ns(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) fail("clock_gettime failed");
    return (uint64_t)t.tv_sec * 1000000000 + (uint64_t)t.tv_nsec;
}
static int extension(const char *list, const char *name) {
    if (!list) return 0;
    size_t n = strlen(name);
    for (const char *p = list; (p = strstr(p, name)); p += n)
        if ((p == list || p[-1] == ' ') && (p[n] == '\0' || p[n] == ' ')) return 1;
    return 0;
}
static GLuint shader(GLenum type, const char *source) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &source, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) { char log[1024]; glGetShaderInfoLog(s, sizeof(log), NULL, log); fprintf(stderr, "shader compilation failed: %s\n", log); exit(1); }
    return s;
}
int main(int argc, char **argv) {
    unsigned seconds = 0;
    int software = 0;
    const char *node = NULL, *duration = NULL;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--seconds") && !duration && i + 1 < argc) duration = argv[++i];
        else if (!strcmp(argv[i], "--render-node") && !node && !software && i + 1 < argc) node = argv[++i];
        else if (!strcmp(argv[i], "--software") && !node && !software) software = 1;
        else fail("usage: t6040-gl-render --seconds 1..600 (--render-node /dev/dri/renderD... | --software)");
    }
    if (!duration || !*duration || (!node && !software)) fail("duration and exactly one rendering mode required");
    for (const char *p = duration; *p; ++p) {
        if (*p < '0' || *p > '9' || seconds > 600) fail("seconds must be an integer in 1..600");
        seconds = seconds * 10 + (unsigned)(*p - '0');
    }
    if (!seconds || seconds > 600) fail("seconds must be an integer in 1..600");

    int fd = -1;
    struct gbm_device *gbm = NULL;
    if (node) {
        const char prefix[] = "/dev/dri/renderD";
        if (strncmp(node, prefix, sizeof(prefix) - 1) || !node[sizeof(prefix) - 1]) fail("expected /dev/dri/renderD<number>");
        for (const char *p = node + sizeof(prefix) - 1; *p; ++p)
            if (*p < '0' || *p > '9') fail("expected /dev/dri/renderD<number>");
        fd = open(node, O_RDWR | O_CLOEXEC);
        if (fd < 0) { perror("opening render node"); return 1; }
        struct stat st;
        if (fstat(fd, &st) || !S_ISCHR(st.st_mode) || major(st.st_rdev) != 226 || minor(st.st_rdev) < 128 || minor(st.st_rdev) > 255)
            fail("not a DRM render node");
        gbm = gbm_create_device(fd);
        if (!gbm) fail("gbm_create_device failed");
    } else if (setenv("LIBGL_ALWAYS_SOFTWARE", "1", 1)) fail("setenv failed");

    const char *client = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
    if (!extension(client, "EGL_EXT_platform_base") ||
        !extension(client, software ? "EGL_MESA_platform_surfaceless" : "EGL_KHR_platform_gbm"))
        fail("required EGL platform extension unavailable");
    PFNEGLGETPLATFORMDISPLAYEXTPROC platform = (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (!platform) fail("eglGetPlatformDisplayEXT unavailable");
    EGLDisplay display = platform(software ? EGL_PLATFORM_SURFACELESS_MESA : EGL_PLATFORM_GBM_KHR, gbm, NULL);
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, NULL, NULL)) fail("EGL initialization failed");
    const char *ext = eglQueryString(display, EGL_EXTENSIONS);
    if (!extension(ext, "EGL_KHR_surfaceless_context")) fail("surfaceless EGL context unavailable");
    if (node) {
        PFNEGLGETDISPLAYDRIVERNAMEPROC driver = (PFNEGLGETDISPLAYDRIVERNAMEPROC)eglGetProcAddress("eglGetDisplayDriverName");
        if (!extension(ext, "EGL_MESA_query_driver") || !driver) fail("cannot verify EGL driver");
        const char *name = driver(display);
        /* GBM preserves the DRM name; Mesa aliases Aurora to the Asahi Gallium driver. */
        if (!name || (strcmp(name, "asahi") && strcmp(name, "aurora"))) fail("render node did not select the Asahi/Aurora EGL driver");
    }
    if (!eglBindAPI(EGL_OPENGL_ES_API)) fail("eglBindAPI failed");
    const EGLint config_attrs[] = { EGL_SURFACE_TYPE, EGL_DONT_CARE, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE };
    EGLConfig config; EGLint count;
    if (!eglChooseConfig(display, config_attrs, &config, 1, &count) || count != 1) fail("no EGL GLES2 config");
    const EGLint context_attrs[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attrs);
    if (context == EGL_NO_CONTEXT || !eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) fail("surfaceless EGL context failed");
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    if (!renderer || !*renderer) fail("GL_RENDERER unavailable");
    char lower[256]; size_t len = strlen(renderer);
    if (len >= sizeof(lower)) fail("GL_RENDERER too long");
    for (size_t i = 0; i <= len; ++i) lower[i] = (char)tolower((unsigned char)renderer[i]);
    if (node && (strstr(lower, "llvmpipe") || strstr(lower, "softpipe") || strstr(lower, "swrast") || strstr(lower, "software")))
        fail("software renderer rejected for render node");
    printf("GL_RENDER_DEVICE %s\n", renderer); fflush(stdout);
    GLuint texture, framebuffer;
    glGenTextures(1, &texture); glBindTexture(GL_TEXTURE_2D, texture);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, SIDE, SIDE, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glGenFramebuffers(1, &framebuffer); glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) fail("GL framebuffer incomplete");

    const char *vs = "attribute vec2 pos; void main(){gl_Position=vec4(pos,0.0,1.0);}";
    const char *fs = "precision mediump float; uniform float phase; void main(){"
        "float x=mod(floor(gl_FragCoord.x/8.0),2.0); float y=mod(floor(gl_FragCoord.y/8.0),2.0);"
        "gl_FragColor=vec4(mod(x+y+phase,2.0),x,phase,1.0);}";
    GLuint vert = shader(GL_VERTEX_SHADER, vs), frag = shader(GL_FRAGMENT_SHADER, fs), program = glCreateProgram();
    glAttachShader(program, vert); glAttachShader(program, frag); glBindAttribLocation(program, 0, "pos"); glLinkProgram(program);
    GLint linked = 0; glGetProgramiv(program, GL_LINK_STATUS, &linked);
    if (!linked) { char log[1024]; glGetProgramInfoLog(program, sizeof(log), NULL, log); fprintf(stderr, "program link failed: %s\n", log); return 1; }
    glUseProgram(program);
    GLint phase = glGetUniformLocation(program, "phase");
    if (phase < 0) fail("phase uniform unavailable");
    const GLfloat vertices[] = { -1, -1, 3, -1, -1, 3 };
    GLuint buffer; glGenBuffers(1, &buffer); glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glBufferData(GL_ARRAY_BUFFER, sizeof(vertices), vertices, GL_STATIC_DRAW);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, 0); glEnableVertexAttribArray(0);
    glViewport(0, 0, SIDE, SIDE); glDisable(GL_DITHER);
    if (glGetError() != GL_NO_ERROR) fail("GL setup failed");

    uint8_t pixels[SIDE * SIDE * 4];
    uint64_t frames = 0, start = now_ns(), elapsed, next = 1000;
    do {
        unsigned p = (unsigned)(frames & 1);
        glUniform1f(phase, (GLfloat)p);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        glReadPixels(0, 0, SIDE, SIDE, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
        if (glGetError() != GL_NO_ERROR) fail("GL draw/readback failed");
        for (unsigned y = 0; y < SIDE; ++y) for (unsigned x = 0; x < SIDE; ++x) {
            const uint8_t *pixel = pixels + (y * SIDE + x) * 4;
            if (pixel[0] != 255 * (((x / 8) + (y / 8) + p) & 1) || pixel[1] != 255 * ((x / 8) & 1) ||
                pixel[2] != 255 * p || pixel[3] != 255) fail("pixel mismatch");
        }
        ++frames;
        elapsed = (now_ns() - start) / 1000000;
        if (elapsed >= next) {
            printf("GL_RENDER_PROGRESS frames=%" PRIu64 " elapsed_ms=%" PRIu64 "\n", frames, elapsed); fflush(stdout);
            next = (elapsed / 1000 + 1) * 1000;
        }
    } while (elapsed < (uint64_t)seconds * 1000);
    printf("GL_RENDER_PASS seconds=%u frames=%" PRIu64 " verified=%" PRIu64 " elapsed_ms=%" PRIu64 "\n", seconds, frames, frames, elapsed);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context); eglTerminate(display);
    if (gbm) gbm_device_destroy(gbm);
    if (fd >= 0) close(fd);
    return 0;
}
