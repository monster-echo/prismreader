#include <napi/native_api.h>
#include <dirent.h>
#include <unistd.h>
#include <cstring>
#include <string>
#include <vector>

namespace {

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
    napi_property_descriptor desc[] = {
        {"listDirectoryFd", nullptr, ListDirectoryFd, nullptr, nullptr, nullptr, napi_default, nullptr},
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
