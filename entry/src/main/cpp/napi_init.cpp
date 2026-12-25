#include <napi/native_api.h>

#include <string>
#include <vector>

#include "avcodec_capability.h"
#include "ffmpeg_api.h"

namespace {

std::string GetStringArg(napi_env env, napi_value value) {
  size_t length = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) {
    return "";
  }
  std::vector<char> buffer(length + 1, 0);
  if (napi_get_value_string_utf8(env, value, buffer.data(), buffer.size(), &length) != napi_ok) {
    return "";
  }
  return std::string(buffer.data(), length);
}

struct AsyncJob {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::string operation;
  std::string arg1;
  std::string arg2;
  std::string arg3;
  std::string arg4;
  std::string arg5;
  bool ok = false;
  std::string text;
};

void ExecuteAsync(napi_env env, void* data) {
  (void)env;
  AsyncJob* job = static_cast<AsyncJob*>(data);
  if (job == nullptr) {
    return;
  }
  if (job->operation == "probe") {
    std::string json;
    job->ok = ffmpegbridge::Probe(job->arg1, job->arg2, json);
    job->text = json;
  } else if (job->operation == "capabilities") {
    job->ok = true;
    job->text = avcapability::CodecCapabilitiesJson();
  } else if (job->operation == "startJob") {
    job->ok = ffmpegbridge::StartJob(job->arg1, job->arg2, job->arg3, job->arg4, job->arg5);
  }
}

void CompleteAsync(napi_env env, napi_status status, void* data) {
  AsyncJob* job = static_cast<AsyncJob*>(data);
  if (job == nullptr) {
    return;
  }
  napi_value result = nullptr;
  if (job->operation == "probe" || job->operation == "capabilities") {
    napi_create_string_utf8(env, job->text.c_str(), job->text.size(), &result);
  } else {
    napi_get_boolean(env, job->ok, &result);
  }
  if (status == napi_ok) {
    napi_resolve_deferred(env, job->deferred, result);
  } else {
    napi_value errorText = nullptr;
    napi_create_string_utf8(env, "native task failed", NAPI_AUTO_LENGTH, &errorText);
    napi_reject_deferred(env, job->deferred, errorText);
  }
  if (job->work != nullptr) {
    napi_delete_async_work(env, job->work);
  }
  delete job;
}

napi_value QueueAsync(napi_env env, AsyncJob* job, const char* name) {
  napi_value promise = nullptr;
  napi_create_promise(env, &job->deferred, &promise);
  napi_value resourceName = nullptr;
  napi_create_string_utf8(env, name, NAPI_AUTO_LENGTH, &resourceName);
  napi_create_async_work(env, nullptr, resourceName, ExecuteAsync, CompleteAsync, job, &job->work);
  napi_queue_async_work(env, job->work);
  return promise;
}

napi_value Version(napi_env env, napi_callback_info info) {
  (void)info;
  std::string version = ffmpegbridge::Version();
  napi_value result = nullptr;
  napi_create_string_utf8(env, version.c_str(), version.size(), &result);
  return result;
}

napi_value Configuration(napi_env env, napi_callback_info info) {
  (void)info;
  std::string configuration = ffmpegbridge::Configuration();
  napi_value result = nullptr;
  napi_create_string_utf8(env, configuration.c_str(), configuration.size(), &result);
  return result;
}

napi_value Probe(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = { nullptr, nullptr };
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  AsyncJob* job = new AsyncJob();
  job->operation = "probe";
  if (argc > 0) {
    job->arg1 = GetStringArg(env, argv[0]);
  }
  if (argc > 1) {
    job->arg2 = GetStringArg(env, argv[1]);
  }
  return QueueAsync(env, job, "ffmpeg_probe");
}

napi_value CodecCapabilities(napi_env env, napi_callback_info info) {
  (void)info;
  AsyncJob* job = new AsyncJob();
  job->operation = "capabilities";
  return QueueAsync(env, job, "avcodec_capabilities");
}

napi_value StartJob(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value argv[5] = { nullptr, nullptr, nullptr, nullptr, nullptr };
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  AsyncJob* job = new AsyncJob();
  job->operation = "startJob";
  if (argc > 0) {
    job->arg1 = GetStringArg(env, argv[0]);
  }
  if (argc > 1) {
    job->arg2 = GetStringArg(env, argv[1]);
  }
  if (argc > 2) {
    job->arg3 = GetStringArg(env, argv[2]);
  }
  if (argc > 3) {
    job->arg4 = GetStringArg(env, argv[3]);
  }
  if (argc > 4) {
    job->arg5 = GetStringArg(env, argv[4]);
  }
  return QueueAsync(env, job, "ffmpeg_start");
}

napi_value Progress(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = { nullptr };
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  std::string jobId = argc > 0 ? GetStringArg(env, argv[0]) : "";
  int32_t value = ffmpegbridge::Progress(jobId);
  napi_value result = nullptr;
  napi_create_int32(env, value, &result);
  return result;
}

napi_value State(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = { nullptr };
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  std::string jobId = argc > 0 ? GetStringArg(env, argv[0]) : "";
  std::string state = ffmpegbridge::State(jobId);
  napi_value result = nullptr;
  napi_create_string_utf8(env, state.c_str(), state.size(), &result);
  return result;
}

napi_value Cancel(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = { nullptr };
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  std::string jobId = argc > 0 ? GetStringArg(env, argv[0]) : "";
  ffmpegbridge::Cancel(jobId);
  napi_value result = nullptr;
  napi_get_undefined(env, &result);
  return result;
}

napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor descriptors[] = {
    { "version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "configuration", nullptr, Configuration, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "probe", nullptr, Probe, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "codecCapabilities", nullptr, CodecCapabilities, nullptr, nullptr, nullptr,
      napi_default, nullptr },
    { "startJob", nullptr, StartJob, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "progress", nullptr, Progress, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "state", nullptr, State, nullptr, nullptr, nullptr, napi_default, nullptr },
    { "cancel", nullptr, Cancel, nullptr, nullptr, nullptr, napi_default, nullptr }
  };
  napi_define_properties(env, exports,
    sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
  return exports;
}

napi_module g_ffmpegModule = {
  1,
  0,
  nullptr,
  Init,
  "ffmpegbridge",
  nullptr,
  { 0 }
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterFfmpegBridgeModule(void) {
  napi_module_register(&g_ffmpegModule);
}
