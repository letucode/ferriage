// FFmpeg 原生桥：探测 + 转封装/转码。
// 仅在 include/ 下存在 FFmpeg 头文件时参与编译（见 CMakeLists.txt）。

#include "ffmpeg_api.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/channel_layout.h>
#include <libavutil/error.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include <hilog/log.h>
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace ffmpegbridge {

namespace {

const AVRational kTimeBaseQ = { 1, AV_TIME_BASE };

void FFmpegLogCallback(void* ptr, int level, const char* format, va_list args) {
  if (level > AV_LOG_ERROR) {
    return;
  }
  char line[1024] = { 0 };
  vsnprintf(line, sizeof(line), format, args);
  OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpeg", "%{public}s", line);
}

void EnsureLog() {
  static std::once_flag flag;
  std::call_once(flag, []() {
    av_log_set_level(AV_LOG_ERROR);
    av_log_set_callback(FFmpegLogCallback);
  });
}

void LogAvError(const char* what, int code) {
  char buffer[AV_ERROR_MAX_STRING_SIZE] = { 0 };
  av_strerror(code, buffer, sizeof(buffer));
  OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
    "%{public}s failed: %{public}s (%{public}d)", what, buffer, code);
}

struct Job {
  std::atomic<bool> cancel{ false };
  std::atomic<int> progress{ 0 };
  std::mutex mutex;
  std::string state = "idle";
  std::thread worker;
};

std::mutex g_jobsMutex;
std::map<std::string, std::shared_ptr<Job>> g_jobs;

std::string GetOption(const std::string& options, const std::string& key,
  const std::string& fallback) {
  const std::string pattern = key + "=";
  size_t start = 0;
  while (start < options.size()) {
    size_t end = options.find(';', start);
    if (end == std::string::npos) {
      end = options.size();
    }
    const std::string token = options.substr(start, end - start);
    if (token.compare(0, pattern.size(), pattern) == 0) {
      return token.substr(pattern.size());
    }
    start = end + 1;
  }
  return fallback;
}

int GetIntOption(const std::string& options, const std::string& key, int fallback) {
  const std::string value = GetOption(options, key, "");
  if (value.empty()) {
    return fallback;
  }
  return std::atoi(value.c_str());
}

int64_t GetLongOption(const std::string& options, const std::string& key, int64_t fallback) {
  const std::string value = GetOption(options, key, "");
  if (value.empty()) {
    return fallback;
  }
  try {
    return std::stoll(value);
  } catch (...) {
    return fallback;
  }
}

std::string JsonEscape(const std::string& text) {
  std::string out;
  for (size_t i = 0; i < text.size(); ++i) {
    const char c = text[i];
    if (c == '"' || c == '\\') {
      out += '\\';
      out += c;
    } else if (c == '\n') {
      out += "\\n";
    } else {
      out += c;
    }
  }
  return out;
}

int InterruptCallback(void* opaque) {
  Job* job = static_cast<Job*>(opaque);
  if (job != nullptr && job->cancel.load()) {
    return 1;
  }
  return 0;
}

void SetState(const std::shared_ptr<Job>& job, const std::string& state) {
  if (job == nullptr) {
    return;
  }
  std::lock_guard<std::mutex> lock(job->mutex);
  job->state = state;
}

AVFormatContext* OpenInput(const std::string& url, const std::string& headers,
  const std::shared_ptr<Job>& job) {
  AVFormatContext* input = avformat_alloc_context();
  if (input == nullptr) {
    return nullptr;
  }
  input->interrupt_callback.callback = InterruptCallback;
  input->interrupt_callback.opaque = job.get();
  AVDictionary* options = nullptr;
  av_dict_set(&options, "rw_timeout", "15000000", 0);
  av_dict_set(&options, "stimeout", "15000000", 0);
  av_dict_set(&options, "timeout", "15000000", 0);
  if (!headers.empty()) {
    av_dict_set(&options, "headers", headers.c_str(), 0);
  }
  const int ret = avformat_open_input(&input, url.c_str(), nullptr, &options);
  av_dict_free(&options);
  if (ret < 0 || input == nullptr) {
    LogAvError("avformat_open_input", ret);
    return nullptr;
  }
  const int infoRet = avformat_find_stream_info(input, nullptr);
  if (infoRet < 0) {
    LogAvError("avformat_find_stream_info", infoRet);
    avformat_close_input(&input);
    return nullptr;
  }
  return input;
}

struct EncoderStream {
  int inIndex = -1;
  AVStream* outStream = nullptr;
  AVCodecContext* decoder = nullptr;
  AVCodecContext* encoder = nullptr;
  SwsContext* sws = nullptr;
  SwrContext* swr = nullptr;
  AVAudioFifo* fifo = nullptr;
  int64_t audioPts = 0;
  int64_t lastPts = AV_NOPTS_VALUE;
  bool copy = true;
  bool isVideo = false;
};

struct RunContext {
  std::string outputPath;
  std::shared_ptr<Job> job;
  AVFormatContext* input = nullptr;
  AVFormatContext* output = nullptr;
  int64_t durationUs = 0;
  /** 输出时间线基准（微秒）；<0 表示尚未确定 */
  int64_t shiftUs = -1;
  EncoderStream video;
  EncoderStream audio;
};

void UpdateProgress(RunContext& rc, int64_t pts, AVRational timeBase) {
  if (rc.durationUs <= 0 || pts == AV_NOPTS_VALUE || pts < 0) {
    return;
  }
  const int64_t micros = av_rescale_q(pts, timeBase, kTimeBaseQ);
  int value = static_cast<int>(micros * 100 / rc.durationUs);
  value = std::max(1, std::min(99, value));
  rc.job->progress.store(value);
}

int WritePacket(RunContext& rc, AVPacket* packet, AVStream* outStream,
  AVRational sourceBase) {
  AVFormatContext* output = rc.output;
  packet->stream_index = outStream->index;
  av_packet_rescale_ts(packet, sourceBase, outStream->time_base);
  if (rc.shiftUs > 0) {
    const int64_t shift = av_rescale_q(rc.shiftUs, AV_TIME_BASE_Q, outStream->time_base);
    if (packet->pts != AV_NOPTS_VALUE) {
      packet->pts = std::max<int64_t>(0, packet->pts - shift);
    }
    if (packet->dts != AV_NOPTS_VALUE) {
      packet->dts = std::max<int64_t>(0, packet->dts - shift);
    }
  }
  const int64_t pts = packet->pts;
  const int64_t dts = packet->dts;
  const int64_t duration = packet->duration;
  const int size = packet->size;
  const int ret = av_interleaved_write_frame(output, packet);
  if (ret < 0) {
    char buffer[AV_ERROR_MAX_STRING_SIZE] = { 0 };
    av_strerror(ret, buffer, sizeof(buffer));
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "write packet failed idx=%{public}d pts=%{public}lld dts=%{public}lld "
      "dur=%{public}lld size=%{public}d codec=%{public}d src=%{public}d/%{public}d "
      "out=%{public}d/%{public}d err=%{public}s",
      outStream->index, static_cast<long long>(pts), static_cast<long long>(dts),
      static_cast<long long>(duration), size,
      static_cast<int>(outStream->codecpar->codec_id),
      sourceBase.num, sourceBase.den, outStream->time_base.num, outStream->time_base.den,
      buffer);
  }
  if (output->pb != nullptr) {
    avio_flush(output->pb);
  }
  return ret;
}

int DrainEncoder(RunContext& rc, EncoderStream& es) {
  AVPacket* packet = av_packet_alloc();
  if (packet == nullptr) {
    return AVERROR(ENOMEM);
  }
  while (true) {
    const int ret = avcodec_receive_packet(es.encoder, packet);
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) {
      break;
    }
    if (ret < 0) {
      av_packet_free(&packet);
      return ret;
    }
    const int writeRet = WritePacket(rc, packet, es.outStream, es.encoder->time_base);
    av_packet_unref(packet);
    if (writeRet < 0) {
      av_packet_free(&packet);
      return writeRet;
    }
  }
  av_packet_free(&packet);
  return 0;
}

int EncodeVideoFrame(RunContext& rc, EncoderStream& es, AVFrame* frame, int64_t pts) {
  AVFrame* converted = av_frame_alloc();
  if (converted == nullptr) {
    return AVERROR(ENOMEM);
  }
  converted->format = es.encoder->pix_fmt;
  converted->width = es.encoder->width;
  converted->height = es.encoder->height;
  if (av_frame_get_buffer(converted, 0) < 0) {
    av_frame_free(&converted);
    return AVERROR(ENOMEM);
  }
  sws_scale(es.sws, frame->data, frame->linesize, 0, frame->height,
    converted->data, converted->linesize);
  converted->pts = pts;
  int ret = avcodec_send_frame(es.encoder, converted);
  if (ret == AVERROR(EAGAIN)) {
    DrainEncoder(rc, es);
    ret = avcodec_send_frame(es.encoder, converted);
  }
  av_frame_free(&converted);
  if (ret < 0) {
    LogAvError("avcodec_send_frame(video)", ret);
    return ret;
  }
  return DrainEncoder(rc, es);
}

int EncodeAudioFifo(RunContext& rc, EncoderStream& es) {
  const int frameSize = es.encoder->frame_size > 0 ? es.encoder->frame_size : 1024;
  while (av_audio_fifo_size(es.fifo) >= frameSize) {
    AVFrame* outFrame = av_frame_alloc();
    if (outFrame == nullptr) {
      return AVERROR(ENOMEM);
    }
    outFrame->nb_samples = frameSize;
    outFrame->format = es.encoder->sample_fmt;
    outFrame->sample_rate = es.encoder->sample_rate;
    av_channel_layout_copy(&outFrame->ch_layout, &es.encoder->ch_layout);
    if (av_frame_get_buffer(outFrame, 0) < 0) {
      av_frame_free(&outFrame);
      return AVERROR(ENOMEM);
    }
    av_audio_fifo_read(es.fifo, reinterpret_cast<void**>(outFrame->data), frameSize);
    outFrame->pts = es.audioPts;
    es.audioPts += frameSize;
    int ret = avcodec_send_frame(es.encoder, outFrame);
    if (ret == AVERROR(EAGAIN)) {
      DrainEncoder(rc, es);
      ret = avcodec_send_frame(es.encoder, outFrame);
    }
    av_frame_free(&outFrame);
    if (ret < 0) {
      LogAvError("avcodec_send_frame(audio)", ret);
      return ret;
    }
    const int drainRet = DrainEncoder(rc, es);
    if (drainRet < 0) {
      return drainRet;
    }
  }
  return 0;
}

int EncodeAudioFrame(RunContext& rc, EncoderStream& es, AVFrame* frame) {
  const int inSamples = frame->nb_samples;
  const int capacity = swr_get_out_samples(es.swr, inSamples);
  if (capacity <= 0) {
    return 0;
  }
  uint8_t** converted = nullptr;
  if (av_samples_alloc_array_and_samples(&converted, nullptr,
    es.encoder->ch_layout.nb_channels, capacity, es.encoder->sample_fmt, 0) < 0) {
    return AVERROR(ENOMEM);
  }
  const int got = swr_convert(es.swr, converted, capacity,
    (const uint8_t**)frame->extended_data, inSamples);
  if (got > 0) {
    av_audio_fifo_write(es.fifo, reinterpret_cast<void**>(converted), got);
  }
  if (converted != nullptr) {
    av_freep(&converted[0]);
    av_freep(&converted);
  }
  return EncodeAudioFifo(rc, es);
}

int64_t NextVideoPts(EncoderStream& es, int64_t pts) {
  if (es.lastPts != AV_NOPTS_VALUE && pts <= es.lastPts) {
    pts = es.lastPts + 1;
  }
  es.lastPts = pts;
  return pts;
}

int DecodeVideoFrames(RunContext& rc, EncoderStream& es) {
  AVFrame* frame = av_frame_alloc();
  if (frame == nullptr) {
    return AVERROR(ENOMEM);
  }
  int ret = 0;
  while (true) {
    ret = avcodec_receive_frame(es.decoder, frame);
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) {
      ret = 0;
      break;
    }
    if (ret < 0) {
      break;
    }
    int64_t pts = frame->best_effort_timestamp;
    if (pts == AV_NOPTS_VALUE) {
      pts = frame->pts;
    }
    if (pts == AV_NOPTS_VALUE) {
      pts = 0;
    }
    UpdateProgress(rc, pts, rc.input->streams[es.inIndex]->time_base);
    const int64_t outPts = NextVideoPts(es, av_rescale_q(pts,
      rc.input->streams[es.inIndex]->time_base, es.encoder->time_base));
    ret = EncodeVideoFrame(rc, es, frame, outPts);
    av_frame_unref(frame);
    if (ret < 0) {
      break;
    }
  }
  av_frame_free(&frame);
  return ret;
}

int DecodeAudioFrames(RunContext& rc, EncoderStream& es) {
  AVFrame* frame = av_frame_alloc();
  if (frame == nullptr) {
    return AVERROR(ENOMEM);
  }
  int ret = 0;
  while (true) {
    ret = avcodec_receive_frame(es.decoder, frame);
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) {
      ret = 0;
      break;
    }
    if (ret < 0) {
      break;
    }
    ret = EncodeAudioFrame(rc, es, frame);
    av_frame_unref(frame);
    if (ret < 0) {
      break;
    }
  }
  av_frame_free(&frame);
  return ret;
}

int ProcessVideoPacket(RunContext& rc, AVPacket* packet) {
  EncoderStream& es = rc.video;
  if (es.copy) {
    const int64_t pts = packet->pts;
    if (pts != AV_NOPTS_VALUE) {
      UpdateProgress(rc, pts, rc.input->streams[es.inIndex]->time_base);
    }
    return WritePacket(rc, packet, es.outStream,
      rc.input->streams[es.inIndex]->time_base);
  }
  int ret = avcodec_send_packet(es.decoder, packet);
  if (ret == AVERROR(EAGAIN)) {
    ret = DecodeVideoFrames(rc, es);
    if (ret < 0) {
      return ret;
    }
    ret = avcodec_send_packet(es.decoder, packet);
  }
  if (ret < 0) {
    return ret;
  }
  return DecodeVideoFrames(rc, es);
}

int ProcessAudioPacket(RunContext& rc, AVPacket* packet) {
  EncoderStream& es = rc.audio;
  if (es.copy) {
    const int64_t pts = packet->pts;
    if (pts != AV_NOPTS_VALUE) {
      UpdateProgress(rc, pts, rc.input->streams[es.inIndex]->time_base);
    }
    return WritePacket(rc, packet, es.outStream,
      rc.input->streams[es.inIndex]->time_base);
  }
  int ret = avcodec_send_packet(es.decoder, packet);
  if (ret == AVERROR(EAGAIN)) {
    ret = DecodeAudioFrames(rc, es);
    if (ret < 0) {
      return ret;
    }
    ret = avcodec_send_packet(es.decoder, packet);
  }
  if (ret < 0) {
    return ret;
  }
  return DecodeAudioFrames(rc, es);
}

bool SetupCopy(RunContext& rc, int inIndex, EncoderStream& es, bool isVideo) {
  AVStream* inputStream = rc.input->streams[inIndex];
  es.inIndex = inIndex;
  es.isVideo = isVideo;
  es.copy = true;
  es.outStream = avformat_new_stream(rc.output, nullptr);
  if (es.outStream == nullptr) {
    return false;
  }
  es.outStream->time_base = inputStream->time_base;
  if (avcodec_parameters_copy(es.outStream->codecpar, inputStream->codecpar) < 0) {
    return false;
  }
  es.outStream->codecpar->codec_tag = 0;
  return true;
}

bool SetupVideoEncode(RunContext& rc, int inIndex, EncoderStream& es,
  const std::string& options) {
  AVStream* inputStream = rc.input->streams[inIndex];
  es.inIndex = inIndex;
  es.isVideo = true;
  es.copy = false;

  const AVCodec* decoder = avcodec_find_decoder(inputStream->codecpar->codec_id);
  if (decoder == nullptr) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "video decoder missing codec=%{public}d", static_cast<int>(inputStream->codecpar->codec_id));
    return false;
  }
  es.decoder = avcodec_alloc_context3(decoder);
  if (es.decoder == nullptr) {
    return false;
  }
  avcodec_parameters_to_context(es.decoder, inputStream->codecpar);
  const int decRet = avcodec_open2(es.decoder, decoder, nullptr);
  if (decRet < 0) {
    LogAvError("open video decoder", decRet);
    return false;
  }

  const std::string videoCodec = GetOption(options, "vcodec", "h264");
  const AVCodec* encoder = nullptr;
  if (videoCodec == "h264") {
    encoder = avcodec_find_encoder_by_name("libopenh264");
    if (encoder == nullptr) {
      encoder = avcodec_find_encoder(AV_CODEC_ID_H264);
    }
  } else if (videoCodec == "hevc") {
    encoder = avcodec_find_encoder_by_name("libkvazaar");
    if (encoder == nullptr) {
      encoder = avcodec_find_encoder(AV_CODEC_ID_HEVC);
    }
  } else if (videoCodec == "vp9") {
    encoder = avcodec_find_encoder_by_name("libvpx-vp9");
  } else if (videoCodec == "vp8") {
    encoder = avcodec_find_encoder_by_name("libvpx");
  } else if (videoCodec == "av1") {
    encoder = avcodec_find_encoder_by_name("libaom-av1");
  } else {
    encoder = avcodec_find_encoder_by_name(videoCodec.c_str());
  }
  if (encoder == nullptr) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "video encoder missing codec=%{public}s", videoCodec.c_str());
    return false;
  }
  es.encoder = avcodec_alloc_context3(encoder);
  if (es.encoder == nullptr) {
    return false;
  }

  int width = inputStream->codecpar->width;
  int height = inputStream->codecpar->height;
  if (width <= 0 || height <= 0) {
    return false;
  }
  const int maxHeight = GetIntOption(options, "maxheight", 720);
  if (maxHeight > 0 && height > maxHeight) {
    width = static_cast<int>(width * (static_cast<double>(maxHeight) / height));
    height = maxHeight;
  }
  // OpenH264 requires both dimensions to be multiples of 16.
  width = (width / 16) * 16;
  height = (height / 16) * 16;
  if (width < 16) {
    width = 16;
  }
  if (height < 16) {
    height = 16;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg",
    "encode size %{public}dx%{public}d", width, height);

  AVRational frameRate = inputStream->avg_frame_rate;
  if (frameRate.num <= 0 || frameRate.den <= 0) {
    frameRate = { 25, 1 };
  }
  const int fps = std::max(1, static_cast<int>(av_q2d(frameRate)));

  es.encoder->width = width;
  es.encoder->height = height;
  es.encoder->pix_fmt = encoder->pix_fmts != nullptr ? encoder->pix_fmts[0] : AV_PIX_FMT_YUV420P;
  es.encoder->time_base = { 1, fps };
  es.encoder->framerate = { fps, 1 };
  es.encoder->gop_size = fps * 2;
  es.encoder->max_b_frames = 0;
  es.encoder->bit_rate = GetIntOption(options, "vbitrate", 2000000);
  es.encoder->thread_count = 0;

  if (avcodec_open2(es.encoder, encoder, nullptr) < 0) {
    return false;
  }

  es.outStream = avformat_new_stream(rc.output, nullptr);
  if (es.outStream == nullptr) {
    return false;
  }
  es.outStream->time_base = es.encoder->time_base;
  if (avcodec_parameters_from_context(es.outStream->codecpar, es.encoder) < 0) {
    return false;
  }

  AVPixelFormat sourceFormat = es.decoder->pix_fmt;
  if (sourceFormat == AV_PIX_FMT_NONE) {
    sourceFormat = static_cast<AVPixelFormat>(inputStream->codecpar->format);
  }
  if (sourceFormat == AV_PIX_FMT_NONE) {
    sourceFormat = AV_PIX_FMT_YUV420P;
  }
  es.sws = sws_getContext(inputStream->codecpar->width, inputStream->codecpar->height,
    sourceFormat, width, height, es.encoder->pix_fmt, SWS_BILINEAR, nullptr, nullptr, nullptr);
  return es.sws != nullptr;
}

bool SetupAudioEncode(RunContext& rc, int inIndex, EncoderStream& es,
  const std::string& options) {
  AVStream* inputStream = rc.input->streams[inIndex];
  es.inIndex = inIndex;
  es.isVideo = false;
  es.copy = false;

  const AVCodec* decoder = avcodec_find_decoder(inputStream->codecpar->codec_id);
  if (decoder == nullptr) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "audio decoder missing codec=%{public}d", static_cast<int>(inputStream->codecpar->codec_id));
    return false;
  }
  es.decoder = avcodec_alloc_context3(decoder);
  if (es.decoder == nullptr) {
    return false;
  }
  avcodec_parameters_to_context(es.decoder, inputStream->codecpar);
  const int decRet = avcodec_open2(es.decoder, decoder, nullptr);
  if (decRet < 0) {
    LogAvError("open audio decoder", decRet);
    return false;
  }

  const std::string audioCodec = GetOption(options, "acodec", "aac");
  const AVCodec* encoder = nullptr;
  if (audioCodec == "aac") {
    encoder = avcodec_find_encoder_by_name("aac");
    if (encoder == nullptr) {
      encoder = avcodec_find_encoder(AV_CODEC_ID_AAC);
    }
  } else if (audioCodec == "mp3") {
    encoder = avcodec_find_encoder_by_name("libmp3lame");
    if (encoder == nullptr) {
      encoder = avcodec_find_encoder(AV_CODEC_ID_MP3);
    }
  } else if (audioCodec == "opus") {
    encoder = avcodec_find_encoder_by_name("libopus");
  } else if (audioCodec == "vorbis") {
    encoder = avcodec_find_encoder_by_name("libvorbis");
  } else {
    encoder = avcodec_find_encoder_by_name(audioCodec.c_str());
  }
  if (encoder == nullptr) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "audio encoder missing codec=%{public}s", audioCodec.c_str());
    return false;
  }
  es.encoder = avcodec_alloc_context3(encoder);
  if (es.encoder == nullptr) {
    return false;
  }
  es.encoder->sample_fmt = encoder->sample_fmts != nullptr ? encoder->sample_fmts[0]
    : AV_SAMPLE_FMT_FLTP;
  es.encoder->sample_rate = audioCodec == "opus" ? 48000 : 44100;
  av_channel_layout_default(&es.encoder->ch_layout, 2);
  es.encoder->bit_rate = GetIntOption(options, "abitrate", 128000);
  es.encoder->time_base = { 1, es.encoder->sample_rate };
  if (avcodec_open2(es.encoder, encoder, nullptr) < 0) {
    return false;
  }

  es.outStream = avformat_new_stream(rc.output, nullptr);
  if (es.outStream == nullptr) {
    return false;
  }
  es.outStream->time_base = es.encoder->time_base;
  if (avcodec_parameters_from_context(es.outStream->codecpar, es.encoder) < 0) {
    return false;
  }

  AVChannelLayout inputLayout = {};
  if (es.decoder->ch_layout.nb_channels > 0) {
    av_channel_layout_copy(&inputLayout, &es.decoder->ch_layout);
  } else {
    av_channel_layout_default(&inputLayout, 2);
  }
  const int inputRate = es.decoder->sample_rate > 0 ? es.decoder->sample_rate : 44100;
  AVSampleFormat inputFormat = es.decoder->sample_fmt;
  if (inputFormat == AV_SAMPLE_FMT_NONE) {
    inputFormat = static_cast<AVSampleFormat>(inputStream->codecpar->format);
  }
  if (inputFormat == AV_SAMPLE_FMT_NONE) {
    inputFormat = AV_SAMPLE_FMT_FLTP;
  }
  const int allocRet = swr_alloc_set_opts2(&es.swr, &es.encoder->ch_layout,
    es.encoder->sample_fmt, es.encoder->sample_rate, &inputLayout,
    inputFormat, inputRate, 0, nullptr);
  av_channel_layout_uninit(&inputLayout);
  if (allocRet < 0 || es.swr == nullptr || swr_init(es.swr) < 0) {
    return false;
  }
  es.fifo = av_audio_fifo_alloc(es.encoder->sample_fmt,
    es.encoder->ch_layout.nb_channels, 1);
  return es.fifo != nullptr;
}

int FlushVideo(RunContext& rc) {
  EncoderStream& es = rc.video;
  if (es.copy) {
    return 0;
  }
  avcodec_send_packet(es.decoder, nullptr);
  AVFrame* frame = av_frame_alloc();
  if (frame != nullptr) {
    while (avcodec_receive_frame(es.decoder, frame) == 0) {
      int64_t pts = frame->best_effort_timestamp;
      if (pts == AV_NOPTS_VALUE) {
        pts = 0;
      }
      const int64_t outPts = NextVideoPts(es, av_rescale_q(pts,
        rc.input->streams[es.inIndex]->time_base, es.encoder->time_base));
      EncodeVideoFrame(rc, es, frame, outPts);
      av_frame_unref(frame);
    }
    av_frame_free(&frame);
  }
  avcodec_send_frame(es.encoder, nullptr);
  return DrainEncoder(rc, es);
}

int FlushAudio(RunContext& rc) {
  EncoderStream& es = rc.audio;
  if (es.copy) {
    return 0;
  }
  avcodec_send_packet(es.decoder, nullptr);
  AVFrame* frame = av_frame_alloc();
  if (frame != nullptr) {
    while (avcodec_receive_frame(es.decoder, frame) == 0) {
      EncodeAudioFrame(rc, es, frame);
      av_frame_unref(frame);
    }
    av_frame_free(&frame);
  }
  const int frameSize = es.encoder->frame_size > 0 ? es.encoder->frame_size : 1024;
  const int remaining = av_audio_fifo_size(es.fifo);
  if (remaining > 0 && remaining < frameSize) {
    uint8_t** silence = nullptr;
    const int pad = frameSize - remaining;
    if (av_samples_alloc_array_and_samples(&silence, nullptr,
      es.encoder->ch_layout.nb_channels, pad, es.encoder->sample_fmt, 0) >= 0) {
      av_samples_set_silence(silence, 0, pad, es.encoder->ch_layout.nb_channels,
        es.encoder->sample_fmt);
      av_audio_fifo_write(es.fifo, reinterpret_cast<void**>(silence), pad);
      if (silence != nullptr) {
        av_freep(&silence[0]);
        av_freep(&silence);
      }
    }
  }
  EncodeAudioFifo(rc, es);
  avcodec_send_frame(es.encoder, nullptr);
  return DrainEncoder(rc, es);
}

void ReleaseStream(EncoderStream& es) {
  if (es.swr != nullptr) {
    swr_free(&es.swr);
  }
  if (es.sws != nullptr) {
    sws_freeContext(es.sws);
    es.sws = nullptr;
  }
  if (es.fifo != nullptr) {
    av_audio_fifo_free(es.fifo);
    es.fifo = nullptr;
  }
  if (es.decoder != nullptr) {
    avcodec_free_context(&es.decoder);
  }
  if (es.encoder != nullptr) {
    avcodec_free_context(&es.encoder);
  }
}

bool WantsCopyAudio(const std::string& mode) {
  return mode == "remux" || mode == "copyaudio";
}

void Cleanup(RunContext& rc) {
  ReleaseStream(rc.video);
  ReleaseStream(rc.audio);
  if (rc.output != nullptr) {
    if (rc.output->pb != nullptr) {
      avio_closep(&rc.output->pb);
    }
    avformat_free_context(rc.output);
    rc.output = nullptr;
  }
  if (rc.input != nullptr) {
    avformat_close_input(&rc.input);
  }
}

void ExecuteJob(std::shared_ptr<Job> job, std::string inputUrl, std::string outputPath,
  std::string options, std::string headers) {
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg",
    "job start options=%{public}s headers=%{public}d", options.c_str(),
    static_cast<int>(headers.size()));
  RunContext rc;
  rc.job = job;
  rc.outputPath = outputPath;

  const std::string mode = GetOption(options, "mode", "remux");

  rc.input = OpenInput(inputUrl, headers, job);
  if (rc.input == nullptr) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg", "%{public}s", "open input failed");
    SetState(job, job->cancel.load() ? "canceled" : "error");
    return;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg", "%{public}s", "input opened");
  rc.durationUs = rc.input->duration;
  if (rc.durationUs <= 0) {
    rc.durationUs = 0;
  }

  const int videoIndex = av_find_best_stream(rc.input, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
  const int audioIndex = av_find_best_stream(rc.input, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
  const bool hasVideo = videoIndex >= 0;
  const bool hasAudio = audioIndex >= 0;
  const bool processVideo = hasVideo && mode != "audio";
  const int64_t startUs = GetLongOption(options, "startus", 0);
  if (startUs > 0) {
    const int seekRet = avformat_seek_file(rc.input, -1, INT64_MIN, startUs, startUs,
      AVSEEK_FLAG_BACKWARD);
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg",
      "seek startus=%{public}lld ret=%{public}d",
      static_cast<long long>(startUs), seekRet);
  }

  if (!processVideo && !hasAudio) {
    Cleanup(rc);
    SetState(job, "error");
    return;
  }

  const std::string formatOption = GetOption(options, "format", "mp4");
  const char* muxerName = "mp4";
  if (formatOption == "matroska") {
    muxerName = "matroska";
  } else if (formatOption == "webm") {
    muxerName = "webm";
  } else if (formatOption == "avi") {
    muxerName = "avi";
  } else if (formatOption == "mpegts") {
    muxerName = "mpegts";
  } else if (formatOption == "m4a" || formatOption == "ipod") {
    muxerName = "ipod";
  }
  const int allocRet = avformat_alloc_output_context2(&rc.output, nullptr, muxerName, outputPath.c_str());
  if (allocRet < 0 || rc.output == nullptr) {
    LogAvError("avformat_alloc_output_context2", allocRet);
    Cleanup(rc);
    SetState(job, "error");
    return;
  }
  if ((rc.output->oformat->flags & AVFMT_NOFILE) == 0) {
    const int ioRet = avio_open(&rc.output->pb, outputPath.c_str(), AVIO_FLAG_WRITE);
    if (ioRet < 0) {
      LogAvError("avio_open", ioRet);
      Cleanup(rc);
      SetState(job, "error");
      return;
    }
  }
  bool ok = true;
  if (processVideo) {
    const bool transcodeVideo = (mode == "video" || mode == "copyaudio");
    if (transcodeVideo) {
      ok = SetupVideoEncode(rc, videoIndex, rc.video, options);
    } else {
      ok = SetupCopy(rc, videoIndex, rc.video, true);
    }
  }
  if (ok && hasAudio) {
    const bool copyAudio = WantsCopyAudio(mode);
    if (copyAudio) {
      ok = SetupCopy(rc, audioIndex, rc.audio, false);
    } else {
      ok = SetupAudioEncode(rc, audioIndex, rc.audio, options);
    }
  }
  if (!ok) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0001, "FFmpegBrdg",
      "%{public}s", "setup streams failed");
    Cleanup(rc);
    SetState(job, "error");
    return;
  }

  const bool fragmented = GetOption(options, "frag", "0") == "1";
  if (fragmented) {
    av_opt_set(rc.output->priv_data, "movflags",
      "frag_keyframe+empty_moov+default_base_moof", 0);
    av_opt_set_int(rc.output->priv_data, "frag_duration", 500000, 0);
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg", "%{public}s",
      "fragmented mp4 enabled");
  }
  const int headerRet = avformat_write_header(rc.output, nullptr);
  if (headerRet < 0) {
    LogAvError("avformat_write_header", headerRet);
    Cleanup(rc);
    SetState(job, "error");
    return;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg", "%{public}s", "header written");

  AVPacket* packet = av_packet_alloc();
  int result = 0;
  while (packet != nullptr) {
    if (job->cancel.load()) {
      result = AVERROR_EXIT;
      break;
    }
    const int readRet = av_read_frame(rc.input, packet);
    if (readRet < 0) {
      break;
    }
    if (startUs > 0 && rc.shiftUs < 0 && packet->pts != AV_NOPTS_VALUE) {
      rc.shiftUs = av_rescale_q(packet->pts,
        rc.input->streams[packet->stream_index]->time_base, AV_TIME_BASE_Q);
      std::ofstream sidecar((outputPath + ".start").c_str(), std::ios::trunc);
      if (sidecar.is_open()) {
        sidecar << (rc.shiftUs / 1000);
        sidecar.close();
      }
      OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg",
        "shift start=%{public}lld ms", static_cast<long long>(rc.shiftUs / 1000));
    }
    if (processVideo && packet->stream_index == videoIndex) {
      result = ProcessVideoPacket(rc, packet);
    } else if (hasAudio && packet->stream_index == audioIndex) {
      result = ProcessAudioPacket(rc, packet);
    } else {
      av_packet_unref(packet);
      continue;
    }
    av_packet_unref(packet);
    if ((fragmented || formatOption == "mpegts") && result >= 0 &&
      rc.output != nullptr && rc.output->pb != nullptr) {
      avio_flush(rc.output->pb);
    }
    if (result < 0) {
      LogAvError("write packet", result);
      break;
    }
  }
  if (packet != nullptr) {
    av_packet_free(&packet);
  }

  if (result >= 0 && !job->cancel.load()) {
    if (processVideo) {
      FlushVideo(rc);
    }
    if (hasAudio) {
      FlushAudio(rc);
    }
    if (av_write_trailer(rc.output) < 0) {
      result = AVERROR_EXIT;
    }
  }

  const bool canceled = job->cancel.load();
  const bool success = result >= 0 && !canceled;
  OH_LOG_Print(LOG_APP, LOG_INFO, 0x0001, "FFmpegBrdg",
    "job finish result=%{public}d canceled=%{public}d", result, canceled ? 1 : 0);
  Cleanup(rc);

  if (success) {
    job->progress.store(100);
    SetState(job, "done");
  } else {
    std::remove(outputPath.c_str());
    std::remove((outputPath + ".start").c_str());
    SetState(job, canceled ? "canceled" : "error");
  }
}

} // namespace

std::string Version() {
  return std::string(av_version_info());
}

std::string Configuration() {
  return std::string(avcodec_configuration());
}

bool Probe(const std::string& url, const std::string& headers, std::string& outJson) {
  EnsureLog();
  std::shared_ptr<Job> job = std::make_shared<Job>();
  AVFormatContext* input = OpenInput(url, headers, job);
  if (input == nullptr) {
    outJson = "{\"available\":true,\"ok\":false,\"container\":\"\",\"videoCodec\":\"\","
      "\"audioCodec\":\"\",\"pixFmt\":\"\",\"profile\":\"\",\"width\":0,\"height\":0,"
      "\"durationMs\":0,\"hasVideo\":false,\"hasAudio\":false}";
    return false;
  }
  const int videoIndex = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
  const int audioIndex = av_find_best_stream(input, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
  std::string videoCodec;
  std::string audioCodec;
  std::string pixFmt;
  std::string profile;
  int width = 0;
  int height = 0;
  if (videoIndex >= 0) {
    AVCodecParameters* params = input->streams[videoIndex]->codecpar;
    const AVCodecDescriptor* descriptor = avcodec_descriptor_get(params->codec_id);
    videoCodec = descriptor != nullptr ? descriptor->name : "unknown";
    width = params->width;
    height = params->height;
    const char* pixName = av_get_pix_fmt_name(static_cast<AVPixelFormat>(params->format));
    pixFmt = pixName != nullptr ? pixName : "";
    const char* profileName = avcodec_profile_name(params->codec_id, params->profile);
    profile = profileName != nullptr ? profileName : std::to_string(params->profile);
  }
  if (audioIndex >= 0) {
    AVCodecParameters* params = input->streams[audioIndex]->codecpar;
    const AVCodecDescriptor* descriptor = avcodec_descriptor_get(params->codec_id);
    audioCodec = descriptor != nullptr ? descriptor->name : "unknown";
  }
  const std::string container = input->iformat != nullptr && input->iformat->name != nullptr
    ? input->iformat->name : "unknown";
  const AVRational milliBase = { 1, 1000 };
  const int64_t durationMs = input->duration > 0
    ? av_rescale_q(input->duration, kTimeBaseQ, milliBase) : 0;
  avformat_close_input(&input);

  outJson = std::string("{\"available\":true,\"ok\":true,") +
    "\"container\":\"" + JsonEscape(container) + "\"," +
    "\"videoCodec\":\"" + JsonEscape(videoCodec) + "\"," +
    "\"audioCodec\":\"" + JsonEscape(audioCodec) + "\"," +
    "\"pixFmt\":\"" + JsonEscape(pixFmt) + "\"," +
    "\"profile\":\"" + JsonEscape(profile) + "\"," +
    "\"width\":" + std::to_string(width) + "," +
    "\"height\":" + std::to_string(height) + "," +
    "\"durationMs\":" + std::to_string(durationMs) + "," +
    "\"hasVideo\":" + (videoIndex >= 0 ? "true" : "false") + "," +
    "\"hasAudio\":" + (audioIndex >= 0 ? "true" : "false") + "}";
  return true;
}

bool StartJob(const std::string& jobId, const std::string& inputUrl,
  const std::string& outputPath, const std::string& options,
  const std::string& headers) {
  EnsureLog();
  if (jobId.empty() || inputUrl.empty() || outputPath.empty()) {
    return false;
  }
  std::shared_ptr<Job> job = std::make_shared<Job>();
  job->state = "running";
  {
    std::lock_guard<std::mutex> lock(g_jobsMutex);
    auto existing = g_jobs.find(jobId);
    if (existing != g_jobs.end()) {
      existing->second->cancel.store(true);
      if (existing->second->worker.joinable()) {
        existing->second->worker.join();
      }
    }
    g_jobs[jobId] = job;
  }
  std::remove(outputPath.c_str());
  job->worker = std::thread([job, inputUrl, outputPath, options, headers]() {
    ExecuteJob(job, inputUrl, outputPath, options, headers);
  });
  job->worker.detach();
  return true;
}

int Progress(const std::string& jobId) {
  std::lock_guard<std::mutex> lock(g_jobsMutex);
  auto it = g_jobs.find(jobId);
  if (it == g_jobs.end()) {
    return 0;
  }
  return it->second->progress.load();
}

std::string State(const std::string& jobId) {
  std::shared_ptr<Job> job;
  {
    std::lock_guard<std::mutex> lock(g_jobsMutex);
    auto it = g_jobs.find(jobId);
    if (it == g_jobs.end()) {
      return "idle";
    }
    job = it->second;
  }
  std::lock_guard<std::mutex> lock(job->mutex);
  return job->state;
}

void Cancel(const std::string& jobId) {
  std::lock_guard<std::mutex> lock(g_jobsMutex);
  auto it = g_jobs.find(jobId);
  if (it == g_jobs.end()) {
    return;
  }
  it->second->cancel.store(true);
}

} // namespace ffmpegbridge
