#include <napi/native_api.h>
#include <ace/xcomponent/native_interface_xcomponent.h>
#include <hilog/log.h>
#include "include/page_curl_renderer.h"
#include "include/xcomponent_bridge.h"
#include <dirent.h>
#include <unistd.h>
#include <cstring>
#include <string>
#include <vector>

namespace {

namespace {

bool ReadPageImage(napi_env env, napi_value value, int width, int height, int stride, prism_curl::PageImage& out) {
    bool isBuffer = false;
    if (napi_is_arraybuffer(env, value, &isBuffer) != napi_ok || !isBuffer) return false;
    void* data = nullptr;
    size_t length = 0;
    if (napi_get_arraybuffer_info(env, value, &data, &length) != napi_ok || !data || length == 0) return false;
    out.width = width;
    out.height = height;
    out.stride = stride;
    out.pixels.assign(static_cast<uint8_t*>(data), static_cast<uint8_t*>(data) + length);
    return true;
}

napi_value UploadPageCurl(napi_env env, napi_callback_info info) {
    size_t argc = 15;
    napi_value args[15];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    napi_value result;
    napi_get_boolean(env, false, &result);
    if (argc < 6) return result;
    int32_t width = 0;
    int32_t height = 0;
    if (napi_get_value_int32(env, args[4], &width) != napi_ok ||
        napi_get_value_int32(env, args[5], &height) != napi_ok || width <= 0 || height <= 0) {
        return result;
    }
    int32_t stride = width * 4;
    if (argc >= 7) {
        int32_t s = 0;
        if (napi_get_value_int32(env, args[6], &s) == napi_ok && s >= width * 4) stride = s;
    }
    bool singlePage = false;
    bool darkMode = false;
    bool isBgra = false;
    double paperR = 0.957;
    double paperG = 0.925;
    double paperB = 0.847;
    double topPadFrac = 0.0;
    double botPadFrac = 0.0;
    if (argc >= 8) napi_get_value_bool(env, args[7], &singlePage);
    if (argc >= 9) napi_get_value_bool(env, args[8], &darkMode);
    if (argc >= 10) napi_get_value_bool(env, args[9], &isBgra);
    if (argc >= 13) {
        napi_get_value_double(env, args[10], &paperR);
        napi_get_value_double(env, args[11], &paperG);
        napi_get_value_double(env, args[12], &paperB);
    }
    if (argc >= 15) {
        napi_get_value_double(env, args[13], &topPadFrac);
        napi_get_value_double(env, args[14], &botPadFrac);
    }

    prism_curl::PageImage left;
    prism_curl::PageImage right;
    prism_curl::PageImage front;
    prism_curl::PageImage back;
    if ((!singlePage && !ReadPageImage(env, args[0], width, height, stride, left)) ||
        !ReadPageImage(env, args[1], width, height, stride, right) ||
        !ReadPageImage(env, args[2], width, height, stride, front) ||
        !ReadPageImage(env, args[3], width, height, stride, back)) {
        return result;
    }
    OHNativeWindow* window = nullptr;
    uint64_t sw = 0;
    uint64_t sh = 0;
    if (!prism_curl::XComponentBridge::Instance().GetFirstSurface(&window, &sw, &sh)) {
        return result;
    }
    auto& renderer = prism_curl::PageCurlRenderer::Instance();
    renderer.OnSurfaceCreated(window, sw, sh);
    renderer.Upload(left, right, front, back, singlePage, darkMode, isBgra,
                    static_cast<float>(paperR), static_cast<float>(paperG), static_cast<float>(paperB),
                    static_cast<float>(topPadFrac), static_cast<float>(botPadFrac));
    napi_get_boolean(env, true, &result);
    return result;
}

napi_value SetCurlState(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double progress = 0.0;
    double settleWave = 0.0;
    bool backward = false;
    double touchYNorm = 0.55;
    if (argc > 0) napi_get_value_double(env, args[0], &progress);
    if (argc > 1) napi_get_value_double(env, args[1], &settleWave);
    if (argc > 2) napi_get_value_bool(env, args[2], &backward);
    if (argc > 3) napi_get_value_double(env, args[3], &touchYNorm);
    prism_curl::PageCurlRenderer::Instance().SetState(
        static_cast<float>(progress), static_cast<float>(settleWave), backward, static_cast<float>(touchYNorm));
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

napi_value SetCurlProgress(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double progress = 0;
    if (argc > 0) napi_get_value_double(env, args[0], &progress);
    prism_curl::PageCurlRenderer::Instance().SetProgress(static_cast<float>(progress));
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

napi_value ReleasePageCurl(napi_env env, napi_callback_info info) {
    prism_curl::PageCurlRenderer::Instance().Release();
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

napi_value SetCurlBackward(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool backward = false;
    if (argc > 0) napi_get_value_bool(env, args[0], &backward);
    prism_curl::PageCurlRenderer::Instance().SetBackward(backward);
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

} // namespace

/**
 * 通过已打开的目录 fd 枚举直接子项名称。
 *
 * 用户在文件选择器里授权的本机目录是 file://docs/... 这类 URI，fileIo.listFile 只认应用沙箱路径，
 * 直接传 URI 会 ENOENT（13900002）。先用 fs.open(uri) 在授权范围内拿到目录 fd，
 * 再在这里 fdopendir/readdir。非目录或无法枚举时返回 null，由 ArkTS 侧决定回退。
 */
napi_value ListDirectoryFd(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    napi_value nullValue;
    napi_get_null(env, &nullValue);

    int32_t fd = -1;
    if (argc < 1 || napi_get_value_int32(env, args[0], &fd) != napi_ok || fd < 0) {
        return nullValue;
    }

    // fdopendir 会接管 fd 的所有权，这里复制一份，调用方仍可正常 close 原 fd。
    const int dupFd = dup(fd);
    if (dupFd < 0) {
        return nullValue;
    }
    DIR* dir = fdopendir(dupFd);
    if (dir == nullptr) {
        close(dupFd);
        return nullValue;
    }

    std::vector<std::string> names;
    struct dirent* ent = nullptr;
    while ((ent = readdir(dir)) != nullptr) {
        const char* name = ent->d_name;
        if (name == nullptr || strcmp(name, ".") == 0 || strcmp(name, "..") == 0) {
            continue;
        }
        names.emplace_back(name);
    }
    closedir(dir);

    napi_value arr;
    napi_create_array_with_length(env, names.size(), &arr);
    for (size_t i = 0; i < names.size(); i++) {
        napi_value item;
        napi_create_string_utf8(env, names[i].c_str(), NAPI_AUTO_LENGTH, &item);
        napi_set_element(env, arr, static_cast<uint32_t>(i), item);
    }
    return arr;
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok && exportInstance) {
        OH_NativeXComponent* xcomp = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&xcomp)) == napi_ok && xcomp) {
            char idStr[OH_XCOMPONENT_ID_LEN_MAX + 1] = {0};
            uint64_t idLen = OH_XCOMPONENT_ID_LEN_MAX + 1;
            if (OH_NativeXComponent_GetXComponentId(xcomp, idStr, &idLen) == OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
                prism_curl::XComponentBridge::Instance().RegisterXComponent(xcomp, std::string(idStr));
            }
        }
    }
    napi_property_descriptor desc[] = {
        {"listDirectoryFd", nullptr, ListDirectoryFd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"uploadPageCurl", nullptr, UploadPageCurl, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCurlState", nullptr, SetCurlState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCurlProgress", nullptr, SetCurlProgress, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"releasePageCurl", nullptr, ReleasePageCurl, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCurlBackward", nullptr, SetCurlBackward, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module prismReaderModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "prismreader",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterPrismReaderModule(void) {
    napi_module_register(&prismReaderModule);
}
