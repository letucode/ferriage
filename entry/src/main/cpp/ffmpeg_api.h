#ifndef FFMPEG_BRIDGE_API_H
#define FFMPEG_BRIDGE_API_H

#include <string>

// 原生桥内部接口：由 ffmpeg_bridge.cpp 或 ffmpeg_stub.cpp 实现。
namespace ffmpegbridge {

// 返回 FFmpeg 版本；stub 返回 "stub"。
std::string Version();

// 返回 avcodec_configuration()；stub 返回 "stub"。
std::string Configuration();

// 探测输入媒体的容器/编解码信息，写入 outJson，成功返回 true。
// headers 形如 "Authorization: Basic xxx\r\n"，用于直连 WebDAV。
bool Probe(const std::string& url, const std::string& headers, std::string& outJson);

// 启动一个异步兼容任务。options 采用 key=value;key=value 形式。
bool StartJob(const std::string& jobId, const std::string& inputUrl,
  const std::string& outputPath, const std::string& options, const std::string& headers);

// 查询任务进度（0-100）。
int Progress(const std::string& jobId);

// 查询任务状态：idle|running|done|error|canceled|unsupported。
std::string State(const std::string& jobId);

// 取消任务。
void Cancel(const std::string& jobId);

} // namespace ffmpegbridge

#endif
