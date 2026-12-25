/**
 * 文件传输阶段耗时日志。
 * 仅记录阶段事件与毫秒数，用于定位上传/下载首尾延迟，不参与传输逻辑。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'TransferPerf';

export class TransferPerf {
  static log(event: string, detail: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s %{public}s', event, detail);
  }
}
