#include "avcodec_capability.h"

#include <dlfcn.h>
#include <multimedia/player_framework/native_avcapability.h>

#include <cstdint>
#include <sstream>
#include <string>
#include <vector>

namespace avcapability {
namespace {

using GetCapabilityListFn = OH_AVCapability** (*)(OH_AVCodecType, uint32_t*);
using GetMimeTypeFn = const char* (*)(OH_AVCapability*);

std::string EscapeJson(const std::string& text) {
  std::string out;
  for (size_t index = 0; index < text.size(); ++index) {
    const char ch = text[index];
    if (ch == '"' || ch == '\\') {
      out += '\\';
      out += ch;
    } else if (ch == '\n') {
      out += "\\n";
    } else if (ch == '\r') {
      out += "\\r";
    } else if (ch == '\t') {
      out += "\\t";
    } else {
      out += ch;
    }
  }
  return out;
}

std::string JoinInts(const int32_t* values, uint32_t count) {
  if (values == nullptr || count == 0) {
    return "";
  }
  std::ostringstream stream;
  for (uint32_t index = 0; index < count; ++index) {
    if (index > 0) {
      stream << ",";
    }
    stream << values[index];
  }
  return stream.str();
}

std::string VideoDetail(OH_AVCapability* capability, bool encoder) {
  std::ostringstream detail;
  OH_AVRange widthRange = { 0, 0 };
  OH_AVRange heightRange = { 0, 0 };
  OH_AVRange frameRateRange = { 0, 0 };
  int32_t widthAlignment = 0;
  int32_t heightAlignment = 0;
  if (OH_AVCapability_GetVideoWidthRange(capability, &widthRange) == AV_ERR_OK) {
    detail << "width=" << widthRange.minVal << "-" << widthRange.maxVal << ";";
  }
  if (OH_AVCapability_GetVideoHeightRange(capability, &heightRange) == AV_ERR_OK) {
    detail << "height=" << heightRange.minVal << "-" << heightRange.maxVal << ";";
  }
  if (OH_AVCapability_GetVideoWidthAlignment(capability, &widthAlignment) == AV_ERR_OK) {
    detail << "widthAlign=" << widthAlignment << ";";
  }
  if (OH_AVCapability_GetVideoHeightAlignment(capability, &heightAlignment) == AV_ERR_OK) {
    detail << "heightAlign=" << heightAlignment << ";";
  }
  if (OH_AVCapability_GetVideoFrameRateRange(capability, &frameRateRange) == AV_ERR_OK) {
    detail << "fps=" << frameRateRange.minVal << "-" << frameRateRange.maxVal << ";";
  }

  const int32_t* profiles = nullptr;
  uint32_t profileCount = 0;
  if (OH_AVCapability_GetSupportedProfiles(capability, &profiles, &profileCount) == AV_ERR_OK) {
    detail << "profiles=[";
    for (uint32_t index = 0; index < profileCount; ++index) {
      if (index > 0) {
        detail << ",";
      }
      detail << profiles[index];
      const int32_t* levels = nullptr;
      uint32_t levelCount = 0;
      if (OH_AVCapability_GetSupportedLevelsForProfile(capability, profiles[index],
        &levels, &levelCount) == AV_ERR_OK && levelCount > 0) {
        detail << "{levels=" << JoinInts(levels, levelCount) << "}";
      }
    }
    detail << "];";
  }

  const int32_t* pixelFormats = nullptr;
  uint32_t pixelFormatCount = 0;
  if (OH_AVCapability_GetVideoSupportedPixelFormats(capability, &pixelFormats,
    &pixelFormatCount) == AV_ERR_OK && pixelFormatCount > 0) {
    detail << "pixFmt=" << JoinInts(pixelFormats, pixelFormatCount) << ";";
  }

  if (encoder) {
    OH_AVRange bitrateRange = { 0, 0 };
    if (OH_AVCapability_GetEncoderBitrateRange(capability, &bitrateRange) == AV_ERR_OK) {
      detail << "bitrate=" << bitrateRange.minVal << "-" << bitrateRange.maxVal << ";";
    }
  }
  detail << "instances=" << OH_AVCapability_GetMaxSupportedInstances(capability) << ";";
  return detail.str();
}

std::string AudioDetail(OH_AVCapability* capability, bool encoder) {
  std::ostringstream detail;
  const int32_t* sampleRates = nullptr;
  uint32_t sampleRateCount = 0;
  if (OH_AVCapability_GetAudioSupportedSampleRates(capability, &sampleRates,
    &sampleRateCount) == AV_ERR_OK && sampleRateCount > 0) {
    detail << "sampleRates=" << JoinInts(sampleRates, sampleRateCount) << ";";
  }
  OH_AVRange channelRange = { 0, 0 };
  if (OH_AVCapability_GetAudioChannelCountRange(capability, &channelRange) == AV_ERR_OK) {
    detail << "channels=" << channelRange.minVal << "-" << channelRange.maxVal << ";";
  }
  if (encoder) {
    OH_AVRange bitrateRange = { 0, 0 };
    if (OH_AVCapability_GetEncoderBitrateRange(capability, &bitrateRange) == AV_ERR_OK) {
      detail << "bitrate=" << bitrateRange.minVal << "-" << bitrateRange.maxVal << ";";
    }
  }
  detail << "instances=" << OH_AVCapability_GetMaxSupportedInstances(capability) << ";";
  return detail.str();
}

void AppendCodec(std::string& array, OH_AVCapability* capability, const std::string& mime,
  bool video, bool encoder) {
  if (capability == nullptr) {
    return;
  }
  if (!array.empty()) {
    array += ",";
  }
  const char* name = OH_AVCapability_GetName(capability);
  const std::string codecName = name == nullptr ? "" : name;
  const bool hardware = OH_AVCapability_IsHardware(capability);
  const std::string detail = video
    ? VideoDetail(capability, encoder) : AudioDetail(capability, encoder);
  array += "{\"name\":\"" + EscapeJson(codecName) +
    "\",\"mime\":\"" + EscapeJson(mime) +
    "\",\"hardware\":" + (hardware ? "true" : "false") +
    ",\"detail\":\"" + EscapeJson(detail) + "\"}";
}

struct Candidate {
  OH_AVCodecType type;
  const char* mime;
  bool encoder;
  bool video;
};

const Candidate kCandidates[] = {
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/avc", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/hevc", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/mp4v-es", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/mpeg2", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/h263", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/x-vnd.on2.vp8", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/x-vnd.on2.vp9", false, true },
  { OH_AVCODEC_TYPE_VIDEO_DECODER, "video/av01", false, true },
  { OH_AVCODEC_TYPE_VIDEO_ENCODER, "video/avc", true, true },
  { OH_AVCODEC_TYPE_VIDEO_ENCODER, "video/hevc", true, true },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/mp4a-latm", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/mpeg", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/flac", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/vorbis", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/g711mu", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/3gpp", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/amr-wb", false, false },
  { OH_AVCODEC_TYPE_AUDIO_DECODER, "audio/raw", false, false },
  { OH_AVCODEC_TYPE_AUDIO_ENCODER, "audio/mp4a-latm", true, false },
  { OH_AVCODEC_TYPE_AUDIO_ENCODER, "audio/mpeg", true, false },
};

void FillFromList(GetCapabilityListFn listFn, GetMimeTypeFn mimeFn, OH_AVCodecType type,
  bool video, bool encoder, std::string& target) {
  uint32_t count = 0;
  OH_AVCapability** capabilities = listFn(type, &count);
  if (capabilities == nullptr) {
    return;
  }
  for (uint32_t index = 0; index < count; ++index) {
    const char* mime = mimeFn == nullptr ? nullptr : mimeFn(capabilities[index]);
    AppendCodec(target, capabilities[index], mime == nullptr ? "" : mime, video, encoder);
  }
}

void FillFromCandidates(std::string& videoDecoders, std::string& videoEncoders,
  std::string& audioDecoders, std::string& audioEncoders) {
  for (const Candidate& candidate : kCandidates) {
    OH_AVCapability* capability = OH_AVCodec_GetCapability(candidate.mime, candidate.encoder);
    if (capability == nullptr) {
      continue;
    }
    std::string* target = nullptr;
    if (candidate.type == OH_AVCODEC_TYPE_VIDEO_DECODER) {
      target = &videoDecoders;
    } else if (candidate.type == OH_AVCODEC_TYPE_VIDEO_ENCODER) {
      target = &videoEncoders;
    } else if (candidate.type == OH_AVCODEC_TYPE_AUDIO_DECODER) {
      target = &audioDecoders;
    } else {
      target = &audioEncoders;
    }
    AppendCodec(*target, capability, candidate.mime, candidate.video, candidate.encoder);
  }
}

} // namespace

std::string CodecCapabilitiesJson() {
  std::string videoDecoders;
  std::string videoEncoders;
  std::string audioDecoders;
  std::string audioEncoders;

  GetCapabilityListFn listFn = reinterpret_cast<GetCapabilityListFn>(
    dlsym(RTLD_DEFAULT, "OH_AVCodec_GetCapabilityList"));
  GetMimeTypeFn mimeFn = reinterpret_cast<GetMimeTypeFn>(
    dlsym(RTLD_DEFAULT, "OH_AVCapability_GetMimeType"));
  if (listFn != nullptr) {
    FillFromList(listFn, mimeFn, OH_AVCODEC_TYPE_VIDEO_DECODER, true, false, videoDecoders);
    FillFromList(listFn, mimeFn, OH_AVCODEC_TYPE_VIDEO_ENCODER, true, true, videoEncoders);
    FillFromList(listFn, mimeFn, OH_AVCODEC_TYPE_AUDIO_DECODER, false, false, audioDecoders);
    FillFromList(listFn, mimeFn, OH_AVCODEC_TYPE_AUDIO_ENCODER, false, true, audioEncoders);
  }
  if (videoDecoders.empty() && videoEncoders.empty() &&
    audioDecoders.empty() && audioEncoders.empty()) {
    FillFromCandidates(videoDecoders, videoEncoders, audioDecoders, audioEncoders);
  }

  std::string json = "{\"videoDecoders\":[" + videoDecoders +
    "],\"videoEncoders\":[" + videoEncoders +
    "],\"audioDecoders\":[" + audioDecoders +
    "],\"audioEncoders\":[" + audioEncoders + "]}";
  return json;
}

} // namespace avcapability
