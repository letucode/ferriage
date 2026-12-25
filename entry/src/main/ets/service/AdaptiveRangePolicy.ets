/**
 * 自适应 Range 策略。
 * 首块 1MB，最小 256KB，最大 16MB；按吞吐调整块大小与并发连接数。
 */

/** 自适应 Range 策略 */
export class AdaptiveRangePolicy {
  private static readonly FIRST_CHUNK: number = 1024 * 1024;
  private static readonly MIN_CHUNK: number = 256 * 1024;
  private static readonly MAX_CHUNK: number = 16 * 1024 * 1024;
  private static readonly MAX_IN_FLIGHT: number = 32 * 1024 * 1024;
  private static readonly TARGET_MS: number = 2000;
  /** 流式代理首段固定 256KB，后续最大 2MB */
  private static readonly STREAM_FIRST: number = 256 * 1024;
  private static readonly STREAM_MAX: number = 2 * 1024 * 1024;
  static readonly MAX_CONNECTIONS: number = 4;
  private static readonly DEFAULT_CONNECTIONS: number = 4;
  private static readonly MIN_CONNECTIONS: number = 2;
  private static readonly CHUNK_SIZES: number[] = [
    256 * 1024, 512 * 1024, 1024 * 1024, 2 * 1024 * 1024,
    4 * 1024 * 1024, 8 * 1024 * 1024, 16 * 1024 * 1024
  ];

  private chunkBytes: number = AdaptiveRangePolicy.FIRST_CHUNK;
  private connectionCount: number = AdaptiveRangePolicy.DEFAULT_CONNECTIONS;
  private throughputBytesPerMs: number = 0;
  private sampleCount: number = 0;
  private streamFirst: boolean = true;

  /** 当前块大小；remaining > 0 时不超过剩余字节 */
  nextChunkSize(remaining: number = 0): number {
    const size: number = this.chunkBytes;
    if (remaining > 0 && remaining < size) {
      return remaining;
    }
    return size;
  }

  /** 当前建议并发连接数 */
  connections(): number {
    return this.connectionCount;
  }

  /** 流式代理段大小：首段 256KB，之后按吞吐在 256KB–2MB 间调整 */
  nextStreamChunkSize(remaining: number = 0): number {
    const size: number = this.streamFirst
      ? AdaptiveRangePolicy.STREAM_FIRST
      : Math.min(this.chunkBytes, AdaptiveRangePolicy.STREAM_MAX);
    this.streamFirst = false;
    if (remaining > 0 && remaining < size) {
      return remaining;
    }
    return size;
  }

  /** 流式代理预取段数：起步 2，样本足够后 2–4 */
  streamConnections(): number {
    if (this.sampleCount < 3) {
      return 2;
    }
    return Math.max(2, Math.min(4, this.connectionCount));
  }

  /** 总在途字节估算 */
  inFlightBytes(): number {
    return this.chunkBytes * this.connectionCount;
  }

  /** 记录一次 Range 请求结果 */
  onResult(bytes: number, elapsedMs: number, ok: boolean): void {
    if (!ok) {
      this.chunkBytes = this.alignDown(
        Math.max(AdaptiveRangePolicy.MIN_CHUNK, Math.floor(this.chunkBytes / 2)));
      this.connectionCount = Math.max(AdaptiveRangePolicy.MIN_CONNECTIONS,
        this.connectionCount - 1);
      this.clampConnections();
      return;
    }
    if (bytes <= 0 || elapsedMs <= 0) {
      return;
    }
    const current: number = bytes / elapsedMs;
    if (this.sampleCount === 0) {
      this.throughputBytesPerMs = current;
    } else {
      this.throughputBytesPerMs = this.throughputBytesPerMs * 0.7 + current * 0.3;
    }
    this.sampleCount = this.sampleCount + 1;
    if (this.sampleCount < 3 || this.sampleCount % 3 !== 0) {
      return;
    }
    const desired: number = this.throughputBytesPerMs * AdaptiveRangePolicy.TARGET_MS;
    const nextChunk: number = this.alignDown(desired);
    if (nextChunk >= this.chunkBytes * 2 || nextChunk <= this.chunkBytes / 2) {
      this.chunkBytes = nextChunk;
    }
    // bytes/ms 阈值：约 0.5MB/s、2MB/s
    if (this.throughputBytesPerMs < 524) {
      this.connectionCount = 2;
    } else if (this.throughputBytesPerMs < 2097) {
      this.connectionCount = 3;
    } else {
      this.connectionCount = AdaptiveRangePolicy.DEFAULT_CONNECTIONS;
    }
    this.clampConnections();
  }

  /** 对齐到 256KB 的幂次档位 */
  private alignDown(value: number): number {
    if (value <= AdaptiveRangePolicy.MIN_CHUNK) {
      return AdaptiveRangePolicy.MIN_CHUNK;
    }
    if (value >= AdaptiveRangePolicy.MAX_CHUNK) {
      return AdaptiveRangePolicy.MAX_CHUNK;
    }
    let result: number = AdaptiveRangePolicy.MIN_CHUNK;
    for (let index = 0; index < AdaptiveRangePolicy.CHUNK_SIZES.length; index++) {
      const candidate: number = AdaptiveRangePolicy.CHUNK_SIZES[index];
      if (candidate <= value) {
        result = candidate;
      } else {
        break;
      }
    }
    return result;
  }

  /** 限制总在途字节与连接范围 */
  private clampConnections(): void {
    const maxByMemory: number = Math.max(AdaptiveRangePolicy.MIN_CONNECTIONS,
      Math.floor(AdaptiveRangePolicy.MAX_IN_FLIGHT / this.chunkBytes));
    this.connectionCount = Math.max(AdaptiveRangePolicy.MIN_CONNECTIONS,
      Math.min(AdaptiveRangePolicy.DEFAULT_CONNECTIONS,
        Math.min(this.connectionCount, maxByMemory)));
  }
}
