// 未提供 FFmpeg 产物时的空实现，保证工程始终可以编译运行。
// 此时 ArkTS 层会退化为「直连 + AVTranscoder」。

#include "ffmpeg_api.h"

namespace ffmpegbridge {

std::string Version() {
  return "stub";
}

std::string Configuration() {
  return "stub";
}

bool Probe(const std::string& url, const std::string& headers, std::string& outJson) {
  (void)url;
  (void)headers;
  outJson = "{\"available\":false,\"ok\":false,\"container\":\"\",\"videoCodec\":\"\","
    "\"audioCodec\":\"\",\"pixFmt\":\"\",\"profile\":\"\",\"width\":0,\"height\":0,"
    "\"durationMs\":0,\"hasVideo\":false,\"hasAudio\":false}";
  return false;
}

bool StartJob(const std::string& jobId, const std::string& inputUrl,
  const std::string& outputPath, const std::string& options, const std::string& headers) {
  (void)jobId;
  (void)inputUrl;
  (void)outputPath;
  (void)options;
  (void)headers;
  return false;
}

int Progress(const std::string& jobId) {
  (void)jobId;
  return 0;
}

std::string State(const std::string& jobId) {
  (void)jobId;
  return "unsupported";
}

void Cancel(const std::string& jobId) {
  (void)jobId;
}

} // namespace ffmpegbridge
