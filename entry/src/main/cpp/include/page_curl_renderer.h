#pragma once

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <native_window/external_window.h>
#include <cstdint>
#include <mutex>
#include <vector>

namespace prism_curl {

/** 页面纹理数据：RGBA8888 或 BGRA8888，宽度/高度为像素，stride 为每行字节数。 */
struct PageImage {
    std::vector<uint8_t> pixels;
    int width = 0;
    int height = 0;
    int stride = 0;
};

class PageCurlRenderer {
public:
    static PageCurlRenderer& Instance();

    void OnSurfaceCreated(OHNativeWindow* window, uint64_t width, uint64_t height);
    void OnSurfaceChanged(OHNativeWindow* window, uint64_t width, uint64_t height);
    void OnSurfaceDestroyed();

    void Upload(const PageImage& left, const PageImage& right,
                const PageImage& front, const PageImage& back,
                bool singlePage = false, bool darkMode = false, bool isBgra = false,
                float paperR = 0.957f, float paperG = 0.925f, float paperB = 0.847f,
                float topPadFrac = 0.0f, float botPadFrac = 0.0f);
    void SetState(float progress, float settleWave, bool backward, float touchYNorm = 0.55f);
    void SetProgress(float progress);
    void SetBackward(bool backward);
    void Release();

private:
    PageCurlRenderer() = default;
    ~PageCurlRenderer() = default;

    bool EnsureEgl();
    void DestroyEgl();
    bool EnsurePrograms();
    void UploadTexture(GLuint& tex, const PageImage& image);
    void DrawBase(GLuint tex, float x0, float x1, float side, float castShadow, float leafEdgeU, float edgeShadow);
    void BuildFlexibleLeaf(float& outMinX, float& outMaxX);
    void DrawFlexibleLeaf();
    void DrawFrame();

    std::mutex mutex_;
    OHNativeWindow* window_ = nullptr;
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLSurface surface_ = EGL_NO_SURFACE;
    EGLContext context_ = EGL_NO_CONTEXT;
    uint64_t surfaceWidth_ = 0;
    uint64_t surfaceHeight_ = 0;

    GLuint baseProgram_ = 0;
    GLuint leafProgram_ = 0;
    GLuint spineProgram_ = 0;
    GLuint baseVbo_ = 0;
    GLuint leafVbo_ = 0;
    GLuint leafIbo_ = 0;
    GLuint spineVbo_ = 0;
    GLuint leftTex_ = 0;
    GLuint rightTex_ = 0;
    GLuint frontTex_ = 0;
    GLuint backTex_ = 0;

    int pageWidth_ = 0;
    int pageHeight_ = 0;
    float progress_ = 0.0f;
    float settleWave_ = 0.0f;
    float touchYNorm_ = 0.55f;
    bool backward_ = false;
    bool singlePage_ = false;
    bool darkMode_ = false;
    bool isBgra_ = false;
    float paperR_ = 0.957f;
    float paperG_ = 0.925f;
    float paperB_ = 0.847f;
    float topPadFrac_ = 0.0f;
    float botPadFrac_ = 0.0f;
    bool hasPages_ = false;

    std::vector<float> leafVerts_;
    std::vector<unsigned short> leafIndices_;
};

} // namespace prism_curl
