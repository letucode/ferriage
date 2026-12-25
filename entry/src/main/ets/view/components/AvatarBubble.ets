/**
 * 用户头像气泡。
 * 优先显示远程头像，失败或无头像时回退为首字母彩球。
 */

import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { AppTheme, initialsOf } from '../../common/Theme';
import { CloudAccount, createEmptyAccount } from '../../model/Models';
import { AccountStore } from '../../service/AccountStore';
import { AvatarService } from '../../service/AvatarService';

/** 头像气泡 */
@Component
export struct AvatarBubble {
  @Prop @Watch('reload') account: CloudAccount = createEmptyAccount();
  @Prop @Watch('reload') user: string = '';
  @Prop label: string = '';
  @Prop avatarSize: number = 34;
  /** 圆角半径；负数表示保持圆形 */
  @Prop avatarRadius: number = -1;
  @State pixel: image.PixelMap | undefined = undefined;
  /** 上次账号+用户标识：同账号资料刷新时无需重载 */
  private lastKey: string = '';

  aboutToAppear(): void {
    this.lastKey = this.keyOf();
    this.load();
  }

  /** 账号 id + 用户标识 */
  private keyOf(): string {
    const id: string = this.account.serverUrl.length > 0 ? AccountStore.accountId(this.account) : '';
    return `${id}|${this.user}`;
  }

  /** 账号或用户变化后清空并重新加载 */
  private reload(): void {
    const key: string = this.keyOf();
    if (key === this.lastKey) {
      return;
    }
    this.lastKey = key;
    this.pixel = undefined;
    this.load();
  }

  /** 加载头像 */
  private async load(): Promise<void> {
    if (this.user.length === 0) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const wantedUser: string = this.user;
    const result: image.PixelMap | undefined =
      await AvatarService.load(this.account, wantedUser, context.cacheDir);
    if (wantedUser === this.user && result !== undefined) {
      this.pixel = result;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.pixel !== undefined) {
        Image(this.pixel)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else {
        Text(initialsOf(this.label.length > 0 ? this.label : this.user))
          .fontSize(this.avatarSize * 0.34)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
      }
    }
    .width(this.avatarSize)
    .height(this.avatarSize)
    .borderRadius(this.avatarRadius >= 0 ? this.avatarRadius : this.avatarSize / 2)
    .backgroundColor(this.pixel !== undefined ? AppTheme.surfaceAlt : AppTheme.accent)
    .clip(true)
  }
}
