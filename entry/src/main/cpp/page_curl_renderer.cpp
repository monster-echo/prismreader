#include "page_curl_renderer.h"

#include <hilog/log.h>
#include <algorithm>
#include <cmath>

#undef LOG_TAG
#define LOG_TAG "PrismCurlGL"

namespace prism_curl {

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kDegToRad = kPi / 180.0f;
constexpr int kSliceCount = 32;
constexpr int kRowCount = 8;

const char* kBaseVs = R"(
attribute vec2 aPos;
attribute vec2 aUv;
varying vec2 vUv;
void main() {
    vUv = aUv;
    gl_Position = vec4(aPos.x * 2.0 - 1.0, 1.0 - aPos.y * 2.0, 0.0, 1.0);
}
)";

const char* kBaseFs = R"(
precision highp float;
varying vec2 vUv;
uniform sampler2D uTex;
uniform float uSide;        // -1.0 = 左页(中缝在右缘), +1.0 = 右页(中缝在左缘)
uniform float uCastShadow;  // 0.0 ~ 1.0 翻页过程环境投影（静止时为 0）
uniform float uLeafEdgeU;   // 翻折页外缘投影在本页上的归一化 u 坐标
uniform float uEdgeShadow;  // 0.0 ~ 1.0 随翻折页边缘移动的动态投影强度（静止时为 0）
uniform float uIsBgra;
uniform float uDarkMode;

float castShadowAlpha(float d) {
    float a = 0.0;
    if (d < 0.35) {
        a = mix(0.36, 0.10, d / 0.35);
    } else if (d < 0.78) {
        a = mix(0.10, 0.0, (d - 0.35) / 0.43);
    }
    return a * uCastShadow * (uDarkMode > 0.5 ? 0.70 : 1.0);
}

void main() {
    vec4 texel = texture2D(uTex, vUv);
    vec3 color = (uIsBgra > 0.5) ? texel.bgr : texel.rgb;

    if (abs(uSide) > 0.5) {
        float d = (uSide < 0.0) ? (1.0 - vUv.x) : vUv.x;
        float totalShadow = 0.0;
        if (uCastShadow > 0.001) {
            totalShadow += castShadowAlpha(d);
        }
        // 仅在翻折页真实外缘下方保留极贴近的柔和落地阴影，不向整页扩散暗斑
        if (uEdgeShadow > 0.001) {
            float distFromEdge = (uSide > 0.0) ? (vUv.x - uLeafEdgeU) : (uLeafEdgeU - vUv.x);
            if (distFromEdge > -0.01 && distFromEdge < 0.14) {
                float s = 1.0 - clamp((distFromEdge + 0.01) / 0.15, 0.0, 1.0);
                totalShadow += pow(s, 2.2) * 0.18 * uEdgeShadow * (uDarkMode > 0.5 ? 0.70 : 1.0);
            }
        }
        if (totalShadow > 0.001) {
            color = mix(color, vec3(0.065, 0.045, 0.026), clamp(totalShadow, 0.0, 0.58));
        }
    }
    gl_FragColor = vec4(color, 1.0);
}
)";

const char* kLeafVs = R"(
attribute vec3 aPos;
attribute vec2 aUv;
attribute vec3 aNormal;
attribute float aSinVal;
varying vec2 vUv;
varying vec3 vNormal;
varying float vSinVal;
void main() {
    vUv = aUv;
    vNormal = aNormal;
    vSinVal = aSinVal;
    gl_Position = vec4(aPos.x, aPos.y, aPos.z, 1.0);
}
)";

const char* kLeafFs = R"(
precision highp float;
varying vec2 vUv;
varying vec3 vNormal;
varying float vSinVal;
uniform sampler2D uFront;
uniform sampler2D uBack;
uniform float uIsBgra;
uniform float uDarkMode;
uniform float uSinglePage;
uniform vec3 uPaperColor;

void main() {
    vec3 color;
    if (gl_FrontFacing) {
        vec4 texel = texture2D(uFront, vUv);
        color = (uIsBgra > 0.5) ? texel.bgr : texel.rgb;
    } else {
        vec2 backUv = vec2(1.0 - vUv.x, vUv.y);
        vec4 texel = texture2D(uBack, backUv);
        color = (uIsBgra > 0.5) ? texel.bgr : texel.rgb;
        if (uSinglePage > 0.5) {
            color = mix(uPaperColor * (uDarkMode > 0.5 ? 1.12 : 0.96), color, 0.16);
        }
    }

    // 基于真实 3D 曲面法线的对称物理光照（X 轴对称，跨过 90° 正反面切换零跳变）
    vec3 N = normalize(gl_FrontFacing ? vNormal : -vNormal);
    vec3 L = normalize(vec3(0.0, 0.22, 0.975));
    vec3 V = vec3(0.0, 0.0, 1.0);
    vec3 H = normalize(L + V);

    float spineFade = smoothstep(0.0, 0.18, vUv.x);
    float ndl = clamp(dot(N, L), 0.0, 1.0);

    // 侧转背光压暗：让曲面弯曲弧度清晰立体
    float darkAmount = pow(1.0 - ndl, 1.25) * 0.34 * spineFade * vSinVal * (uDarkMode > 0.5 ? 0.72 : 1.0);
    color = mix(color, vec3(0.095, 0.068, 0.042), clamp(darkAmount, 0.0, 0.48));

    // 拱顶迎光纸面高光（模拟书页弯曲时捕捉环境光）
    float spec = pow(clamp(dot(N, H), 0.0, 1.0), 8.0) * vSinVal * 0.22 * spineFade;
    float lightScale = (uDarkMode > 0.5) ? 0.38 : 1.0;
    vec3 sheenColor = (uDarkMode > 0.5) ? vec3(0.32, 0.35, 0.42) : vec3(1.0, 0.992, 0.965);
    color = mix(color, sheenColor, clamp(spec * lightScale, 0.0, 0.32));

    // 外缘极细纸张切边质感（增强实体单页轮廓）
    float edgeDist = 1.0 - vUv.x;
    if (edgeDist < 0.012 && vSinVal > 0.02) {
        float rim = (1.0 - edgeDist / 0.012) * vSinVal * 0.22;
        color = mix(color, vec3(0.18, 0.14, 0.10), rim);
    }

    gl_FragColor = vec4(color, 1.0);
}
)";

const char* kSpineVs = R"(
attribute vec2 aPos;
attribute float aU;
varying float vU;
void main() {
    vU = aU;
    gl_Position = vec4(aPos.x, aPos.y, 0.0, 1.0);
}
)";

const char* kSpineFs = R"(
precision mediump float;
varying float vU;
uniform float uDarkMode;
void main() {
    float d = abs(vU - 0.5) * 2.0;
    float a = 0.0;
    if (d < 0.16) {
        a = mix(0.38, 0.16, d / 0.16);
    } else {
        a = mix(0.16, 0.0, (d - 0.16) / 0.84);
    }
    a *= (uDarkMode > 0.5 ? 0.65 : 1.0);
    gl_FragColor = vec4(0.0, 0.0, 0.0, a);
}
)";

GLuint Compile(GLenum type, const char* src) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &src, nullptr);
    glCompileShader(shader);
    GLint ok = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[512];
        glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
        OH_LOG_ERROR(LOG_APP, "shader compile failed: %{public}s", log);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint Link(const char* vs, const char* fs) {
    GLuint v = Compile(GL_VERTEX_SHADER, vs);
    GLuint f = Compile(GL_FRAGMENT_SHADER, fs);
    if (!v || !f) return 0;
    GLuint p = glCreateProgram();
    glAttachShader(p, v);
    glAttachShader(p, f);
    glLinkProgram(p);
    glDeleteShader(v);
    glDeleteShader(f);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[512];
        glGetProgramInfoLog(p, sizeof(log), nullptr, log);
        OH_LOG_ERROR(LOG_APP, "program link failed: %{public}s", log);
        glDeleteProgram(p);
        return 0;
    }
    return p;
}

} // namespace

PageCurlRenderer& PageCurlRenderer::Instance() {
    static PageCurlRenderer instance;
    return instance;
}

void PageCurlRenderer::OnSurfaceCreated(OHNativeWindow* window, uint64_t width, uint64_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (window == window_ && display_ != EGL_NO_DISPLAY && surface_ != EGL_NO_SURFACE) {
        surfaceWidth_ = width;
        surfaceHeight_ = height;
        if (eglMakeCurrent(display_, surface_, surface_, context_)) {
            glViewport(0, 0, static_cast<GLsizei>(surfaceWidth_), static_cast<GLsizei>(surfaceHeight_));
        }
        return;
    }
    if (window_ != nullptr || display_ != EGL_NO_DISPLAY) {
        DestroyEgl();
    }
    window_ = window;
    surfaceWidth_ = width;
    surfaceHeight_ = height;
    if (!EnsureEgl()) return;
    if (hasPages_) {
        glViewport(0, 0, static_cast<GLsizei>(surfaceWidth_), static_cast<GLsizei>(surfaceHeight_));
    }
}

void PageCurlRenderer::OnSurfaceChanged(OHNativeWindow* window, uint64_t width, uint64_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (window != window_) {
        DestroyEgl();
        window_ = window;
        surfaceWidth_ = width;
        surfaceHeight_ = height;
        EnsureEgl();
        return;
    }
    surfaceWidth_ = width;
    surfaceHeight_ = height;
    if (display_ != EGL_NO_DISPLAY && surface_ != EGL_NO_SURFACE) {
        if (eglMakeCurrent(display_, surface_, surface_, context_)) {
            glViewport(0, 0, static_cast<GLsizei>(surfaceWidth_), static_cast<GLsizei>(surfaceHeight_));
        }
    }
}

void PageCurlRenderer::OnSurfaceDestroyed() {
    std::lock_guard<std::mutex> lock(mutex_);
    DestroyEgl();
    window_ = nullptr;
}

bool PageCurlRenderer::EnsureEgl() {
    if (display_ != EGL_NO_DISPLAY && surface_ != EGL_NO_SURFACE) return true;
    if (!window_) return false;
    display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (display_ == EGL_NO_DISPLAY || !eglInitialize(display_, nullptr, nullptr)) {
        OH_LOG_ERROR(LOG_APP, "eglInitialize failed");
        return false;
    }
    const EGLint cfgAttrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, 16,
        EGL_NONE
    };
    EGLConfig config = nullptr;
    EGLint num = 0;
    if (!eglChooseConfig(display_, cfgAttrs, &config, 1, &num) || num < 1) {
        OH_LOG_ERROR(LOG_APP, "eglChooseConfig failed");
        return false;
    }
    const EGLint ctxAttrs[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    context_ = eglCreateContext(display_, config, EGL_NO_CONTEXT, ctxAttrs);
    if (context_ == EGL_NO_CONTEXT) {
        OH_LOG_ERROR(LOG_APP, "eglCreateContext failed");
        return false;
    }
    surface_ = eglCreateWindowSurface(display_, config, reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
    if (surface_ == EGL_NO_SURFACE) {
        OH_LOG_ERROR(LOG_APP, "eglCreateWindowSurface failed");
        return false;
    }
    if (!eglMakeCurrent(display_, surface_, surface_, context_)) {
        OH_LOG_ERROR(LOG_APP, "eglMakeCurrent failed");
        return false;
    }
    glViewport(0, 0, static_cast<GLsizei>(surfaceWidth_), static_cast<GLsizei>(surfaceHeight_));
    if (!EnsurePrograms()) return false;
    OH_LOG_INFO(LOG_APP, "EGL ready %{public}llu x %{public}llu",
        static_cast<unsigned long long>(surfaceWidth_), static_cast<unsigned long long>(surfaceHeight_));
    return true;
}

void PageCurlRenderer::DestroyEgl() {
    if (display_ != EGL_NO_DISPLAY) {
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) eglDestroySurface(display_, surface_);
        if (context_ != EGL_NO_CONTEXT) eglDestroyContext(display_, context_);
        eglTerminate(display_);
    }
    display_ = EGL_NO_DISPLAY;
    surface_ = EGL_NO_SURFACE;
    context_ = EGL_NO_CONTEXT;
    baseProgram_ = 0;
    leafProgram_ = 0;
    spineProgram_ = 0;
    baseVbo_ = 0;
    leafVbo_ = 0;
    leafIbo_ = 0;
    spineVbo_ = 0;
    leftTex_ = 0;
    rightTex_ = 0;
    frontTex_ = 0;
    backTex_ = 0;
}

bool PageCurlRenderer::EnsurePrograms() {
    if (baseProgram_ && leafProgram_ && spineProgram_) return true;
    baseProgram_ = Link(kBaseVs, kBaseFs);
    leafProgram_ = Link(kLeafVs, kLeafFs);
    spineProgram_ = Link(kSpineVs, kSpineFs);
    if (!baseProgram_ || !leafProgram_ || !spineProgram_) return false;
    glGenBuffers(1, &baseVbo_);
    glGenBuffers(1, &leafVbo_);
    glGenBuffers(1, &leafIbo_);
    glGenBuffers(1, &spineVbo_);

    // 预生成 32×8 二维柔性网格索引缓冲（支持对角翘角与平滑曲面弯曲）
    leafIndices_.clear();
    leafIndices_.reserve(kSliceCount * kRowCount * 6);
    const int colsPerRow = kSliceCount + 1;
    for (int r = 0; r < kRowCount; r++) {
        for (int c = 0; c < kSliceCount; c++) {
            const unsigned short topLeft = static_cast<unsigned short>(r * colsPerRow + c);
            const unsigned short botLeft = static_cast<unsigned short>((r + 1) * colsPerRow + c);
            const unsigned short topRight = static_cast<unsigned short>(topLeft + 1);
            const unsigned short botRight = static_cast<unsigned short>(botLeft + 1);
            // 正面为逆时针(CCW)，背面自动翻转为顺时针(CW)触发 gl_FrontFacing == false
            leafIndices_.push_back(topLeft);
            leafIndices_.push_back(botLeft);
            leafIndices_.push_back(topRight);
            leafIndices_.push_back(botLeft);
            leafIndices_.push_back(botRight);
            leafIndices_.push_back(topRight);
        }
    }
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, leafIbo_);
    glBufferData(GL_ELEMENT_ARRAY_BUFFER, leafIndices_.size() * sizeof(unsigned short),
                 leafIndices_.data(), GL_STATIC_DRAW);
    return true;
}

void PageCurlRenderer::UploadTexture(GLuint& tex, const PageImage& image) {
    if (image.pixels.empty() || image.width <= 0 || image.height <= 0) return;
    if (!tex) glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);

    int rowPixels = image.width;
    if (image.stride >= image.width * 4) {
        rowPixels = image.stride / 4;
    } else if (image.height > 0) {
        const int inferred = static_cast<int>(image.pixels.size() / (static_cast<size_t>(image.height) * 4));
        if (inferred >= image.width) rowPixels = inferred;
    }
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glPixelStorei(GL_UNPACK_ROW_LENGTH, rowPixels == image.width ? 0 : rowPixels);

    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, image.width, image.height, 0,
        GL_RGBA, GL_UNSIGNED_BYTE, image.pixels.data());
    glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
}

void PageCurlRenderer::Upload(const PageImage& left, const PageImage& right,
    const PageImage& front, const PageImage& back,
    bool singlePage, bool darkMode, bool isBgra,
    float paperR, float paperG, float paperB,
    float topPadFrac, float botPadFrac) {
    std::lock_guard<std::mutex> lock(mutex_);
    pageWidth_ = front.width;
    pageHeight_ = front.height;
    singlePage_ = singlePage;
    darkMode_ = darkMode;
    isBgra_ = isBgra;
    paperR_ = paperR;
    paperG_ = paperG;
    paperB_ = paperB;
    topPadFrac_ = std::max(0.0f, std::min(0.25f, topPadFrac));
    botPadFrac_ = std::max(0.0f, std::min(0.25f, botPadFrac));
    if (!EnsureEgl()) return;
    if (!eglMakeCurrent(display_, surface_, surface_, context_)) return;
    if (!singlePage_) {
        UploadTexture(leftTex_, left);
    }
    UploadTexture(rightTex_, right);
    UploadTexture(frontTex_, front);
    UploadTexture(backTex_, back);
    hasPages_ = true;
    DrawFrame();
}

void PageCurlRenderer::SetState(float progress, float settleWave, bool backward, float touchYNorm) {
    std::lock_guard<std::mutex> lock(mutex_);
    progress_ = std::max(0.0f, std::min(1.0f, progress));
    settleWave_ = settleWave;
    backward_ = backward;
    touchYNorm_ = std::max(-1.0f, std::min(1.0f, touchYNorm));
    DrawFrame();
}

void PageCurlRenderer::SetBackward(bool backward) {
    std::lock_guard<std::mutex> lock(mutex_);
    backward_ = backward;
    if (hasPages_) DrawFrame();
}

void PageCurlRenderer::SetProgress(float progress) {
    std::lock_guard<std::mutex> lock(mutex_);
    progress_ = std::max(0.0f, std::min(1.0f, progress));
    settleWave_ = 0.0f;
    if (hasPages_) DrawFrame();
}

void PageCurlRenderer::Release() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (display_ != EGL_NO_DISPLAY && surface_ != EGL_NO_SURFACE) {
        if (eglMakeCurrent(display_, surface_, surface_, context_)) {
            GLuint textures[] = { leftTex_, rightTex_, frontTex_, backTex_ };
            glDeleteTextures(4, textures);
        }
    }
    leftTex_ = rightTex_ = frontTex_ = backTex_ = 0;
    hasPages_ = false;
    progress_ = 0.0f;
    settleWave_ = 0.0f;
}

void PageCurlRenderer::DrawBase(GLuint tex, float x0, float x1, float side,
                                float castShadow, float leafEdgeU, float edgeShadow) {
    if (!tex) return;
    const float y0 = topPadFrac_;
    const float y1 = 1.0f - botPadFrac_;
    const float verts[] = {
        x0, y0, 0.0f, 0.0f,
        x0, y1, 0.0f, 1.0f,
        x1, y0, 1.0f, 0.0f,
        x1, y1, 1.0f, 1.0f
    };
    glUseProgram(baseProgram_);
    glBindBuffer(GL_ARRAY_BUFFER, baseVbo_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(verts), verts, GL_DYNAMIC_DRAW);
    GLint pos = glGetAttribLocation(baseProgram_, "aPos");
    GLint uv = glGetAttribLocation(baseProgram_, "aUv");
    glEnableVertexAttribArray(pos);
    glVertexAttribPointer(pos, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(0));
    glEnableVertexAttribArray(uv);
    glVertexAttribPointer(uv, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(2 * sizeof(float)));
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, tex);
    glUniform1i(glGetUniformLocation(baseProgram_, "uTex"), 0);
    glUniform1f(glGetUniformLocation(baseProgram_, "uSide"), side);
    glUniform1f(glGetUniformLocation(baseProgram_, "uCastShadow"), castShadow);
    glUniform1f(glGetUniformLocation(baseProgram_, "uLeafEdgeU"), leafEdgeU);
    glUniform1f(glGetUniformLocation(baseProgram_, "uEdgeShadow"), edgeShadow);
    glUniform1f(glGetUniformLocation(baseProgram_, "uIsBgra"), isBgra_ ? 1.0f : 0.0f);
    glUniform1f(glGetUniformLocation(baseProgram_, "uDarkMode"), darkMode_ ? 1.0f : 0.0f);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

void PageCurlRenderer::BuildFlexibleLeaf(float& outMinX, float& outMaxX) {
    outMinX = 0.0f;
    outMaxX = 0.0f;
    if (!frontTex_ || !backTex_) return;

    const bool isNext = !backward_;
    const float p = progress_;
    const float sinVal = std::sin(p * kPi);
    const float maxAngle = singlePage_ ? 115.0f : 180.0f;
    const float bendDirection = isNext ? 1.0f : -1.0f;
    const float sliceNorm = 16.0f / static_cast<float>(kSliceCount);

    // 3D 透视相机参数（强立体透视 + 利用顶部/底部预留空间完整展现拱形轮廓）
    const float camD = singlePage_ ? 3.4f : 4.2f;
    const float pageH = (pageWidth_ > 0 && pageHeight_ > 0)
        ? (static_cast<float>(pageHeight_) / static_cast<float>(pageWidth_))
        : 1.4f;
    const float halfH = pageH * 0.5f;
    const float ds = 1.0f / static_cast<float>(kSliceCount);

    // 书页在 XComponent 中的垂直区域（为 3D 拱起留出上下溢出空间）
    const float bookCenterY = botPadFrac_ - topPadFrac_;
    const float bookHalfH = 1.0f - topPadFrac_ - botPadFrac_;
    // 透视纵向放大上限与可用 headroom 匹配，既呈现强烈 3D 梯形拱起又不被硬裁切
    const float minPad = std::min(topPadFrac_, botPadFrac_);
    const float perspYGain = (minPad >= 0.025f) ? 0.92f : 0.65f;

    // 轻微 X 轴俯仰角
    const float tiltXRad = (sinVal * 1.1f) * kDegToRad;
    const float cosTilt = std::cos(tiltXRad);
    const float sinTilt = std::sin(tiltXRad);

    // 每个顶点 9 个 float: ndcX, ndcY, ndcZ, u, v, nx, ny, nz, rowSin
    leafVerts_.clear();
    leafVerts_.reserve((kRowCount + 1) * (kSliceCount + 1) * 9);

    float midMinX = 1.0f;
    float midMaxX = -1.0f;

    for (int r = 0; r <= kRowCount; r++) {
        const float v = static_cast<float>(r) / static_cast<float>(kRowCount);
        const float y0 = (0.5f - v) * pageH;

        // 模拟手指/拇指从页角掀起的自然对角相位差（起止帧自动归零）
        const float rowLead = touchYNorm_ * (v - 0.5f) * sinVal * 0.13f;
        const float rowP = std::max(0.0f, std::min(1.0f, p + rowLead));
        const float rowSin = std::sin(rowP * kPi);
        const float rowBaseAngleDeg = isNext
            ? (-maxAngle * rowP)
            : (-maxAngle * (1.0f - rowP));
        const float dragCurveDeg = rowSin * 4.3f;

        float curX = 0.0f;
        float curZ = 0.0f;
        float accumAngleDeg = rowBaseAngleDeg;

        auto pushVertex = [&](float x, float z, float u, float angleRad) {
            const float yRot = y0 * cosTilt - z * sinTilt;
            const float zRot = y0 * sinTilt + z * cosTilt;
            const float persp = camD / std::max(0.6f, camD - zRot);
            const float perspY = 1.0f + (persp - 1.0f) * perspYGain;

            float ndcX = 0.0f;
            if (singlePage_) {
                const float centeredX = (x - 0.5f) * persp + 0.5f;
                ndcX = centeredX * 2.0f - 1.0f;
            } else {
                ndcX = x * persp;
            }
            const float ndcY = bookCenterY + (yRot / halfH) * bookHalfH * perspY;
            const float ndcZ = -zRot / camD;

            // 曲面真实法线：切线 (cos, 0, -sin) 对应的正面法线为 (sin, 0, cos)
            const float nx = std::sin(angleRad);
            const float nz = std::cos(angleRad);
            const float ny = -sinTilt * nz * 0.35f;

            leafVerts_.push_back(ndcX);
            leafVerts_.push_back(ndcY);
            leafVerts_.push_back(ndcZ);
            leafVerts_.push_back(u);
            leafVerts_.push_back(v);
            leafVerts_.push_back(nx);
            leafVerts_.push_back(ny);
            leafVerts_.push_back(nz);
            leafVerts_.push_back(rowSin);

            if (r == kRowCount / 2) {
                midMinX = std::min(midMinX, ndcX);
                midMaxX = std::max(midMaxX, ndcX);
            }
        };

        pushVertex(curX, curZ, 0.0f, accumAngleDeg * kDegToRad);
        for (int i = 0; i < kSliceCount; i++) {
            const float t = static_cast<float>(i) / static_cast<float>(kSliceCount - 1);
            const float weight = std::sin(t * kPi * 0.85f) + 0.35f * t;
            const float waveRipple = settleWave_ * std::sin(t * kPi * 1.6f) * 2.4f;
            const float sliceAngleDeg = (bendDirection * dragCurveDeg + waveRipple) * weight * sliceNorm;
            accumAngleDeg += sliceAngleDeg;

            const float rad = accumAngleDeg * kDegToRad;
            curX += ds * std::cos(rad);
            curZ -= ds * std::sin(rad);
            pushVertex(curX, curZ, static_cast<float>(i + 1) * ds, rad);
        }
    }

    outMinX = midMinX;
    outMaxX = midMaxX;
}

void PageCurlRenderer::DrawFlexibleLeaf() {
    if (!frontTex_ || !backTex_ || leafVerts_.empty()) return;

    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_LEQUAL);
    glDepthMask(GL_TRUE);
    glClear(GL_DEPTH_BUFFER_BIT);

    glUseProgram(leafProgram_);
    glBindBuffer(GL_ARRAY_BUFFER, leafVbo_);
    glBufferData(GL_ARRAY_BUFFER, leafVerts_.size() * sizeof(float), leafVerts_.data(), GL_DYNAMIC_DRAW);
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, leafIbo_);

    const GLsizei stride = 9 * sizeof(float);
    GLint pos = glGetAttribLocation(leafProgram_, "aPos");
    GLint uv = glGetAttribLocation(leafProgram_, "aUv");
    GLint norm = glGetAttribLocation(leafProgram_, "aNormal");
    GLint sv = glGetAttribLocation(leafProgram_, "aSinVal");
    glEnableVertexAttribArray(pos);
    glVertexAttribPointer(pos, 3, GL_FLOAT, GL_FALSE, stride, reinterpret_cast<void*>(0));
    glEnableVertexAttribArray(uv);
    glVertexAttribPointer(uv, 2, GL_FLOAT, GL_FALSE, stride, reinterpret_cast<void*>(3 * sizeof(float)));
    glEnableVertexAttribArray(norm);
    glVertexAttribPointer(norm, 3, GL_FLOAT, GL_FALSE, stride, reinterpret_cast<void*>(5 * sizeof(float)));
    glEnableVertexAttribArray(sv);
    glVertexAttribPointer(sv, 1, GL_FLOAT, GL_FALSE, stride, reinterpret_cast<void*>(8 * sizeof(float)));

    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, frontTex_);
    glUniform1i(glGetUniformLocation(leafProgram_, "uFront"), 0);
    glActiveTexture(GL_TEXTURE1);
    glBindTexture(GL_TEXTURE_2D, backTex_);
    glUniform1i(glGetUniformLocation(leafProgram_, "uBack"), 1);
    glUniform1f(glGetUniformLocation(leafProgram_, "uIsBgra"), isBgra_ ? 1.0f : 0.0f);
    glUniform1f(glGetUniformLocation(leafProgram_, "uDarkMode"), darkMode_ ? 1.0f : 0.0f);
    glUniform1f(glGetUniformLocation(leafProgram_, "uSinglePage"), singlePage_ ? 1.0f : 0.0f);
    glUniform3f(glGetUniformLocation(leafProgram_, "uPaperColor"), paperR_, paperG_, paperB_);

    glDrawElements(GL_TRIANGLES, static_cast<GLsizei>(leafIndices_.size()), GL_UNSIGNED_SHORT, nullptr);
    glDisable(GL_DEPTH_TEST);
}

void PageCurlRenderer::DrawFrame() {
    if (!hasPages_ || display_ == EGL_NO_DISPLAY || surface_ == EGL_NO_SURFACE) return;
    if (!eglMakeCurrent(display_, surface_, surface_, context_)) return;

    glViewport(0, 0, static_cast<GLsizei>(surfaceWidth_), static_cast<GLsizei>(surfaceHeight_));
    glClearColor(paperR_, paperG_, paperB_, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_CULL_FACE);

    // 先构建柔性网格并获取真实屏幕轮廓范围，确保底层投影平滑渐入渐出、在 50% 处绝不突变
    float midMinX = 0.0f;
    float midMaxX = 0.0f;
    BuildFlexibleLeaf(midMinX, midMaxX);

    const float sinVal = std::sin(progress_ * kPi);

    auto smoothRamp = [](float x, float edge) -> float {
        const float t = std::max(0.0f, std::min(1.0f, x / edge));
        return t * t * (3.0f - 2.0f * t);
    };

    if (singlePage_) {
        const float rightEdgeU = std::max(0.0f, std::min(1.0f, (midMaxX + 1.0f) * 0.5f));
        DrawBase(rightTex_, 0.0f, 1.0f, 1.0f, 0.0f, rightEdgeU, sinVal);
    } else {
        const float rightEdgeU = std::max(0.0f, std::min(1.0f, midMaxX));
        const float leftEdgeU = std::max(0.0f, std::min(1.0f, midMinX + 1.0f));
        const float rightEdgeShadow = smoothRamp(midMaxX, 0.22f) * sinVal;
        const float leftEdgeShadow = smoothRamp(-midMinX, 0.22f) * sinVal;
        DrawBase(leftTex_, 0.0f, 0.5f, -1.0f, 0.0f, leftEdgeU, leftEdgeShadow);
        DrawBase(rightTex_, 0.5f, 1.0f, 1.0f, 0.0f, rightEdgeU, rightEdgeShadow);
    }

    DrawFlexibleLeaf();

    eglSwapBuffers(display_, surface_);
}

} // namespace prism_curl
