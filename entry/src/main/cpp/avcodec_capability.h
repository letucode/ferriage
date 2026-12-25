#ifndef AVCODEC_CAPABILITY_H
#define AVCODEC_CAPABILITY_H

#include <string>

// 本机 AVCodec 能力枚举；结果以 JSON 字符串返回。
namespace avcapability {

std::string CodecCapabilitiesJson();

} // namespace avcapability

#endif // AVCODEC_CAPABILITY_H
