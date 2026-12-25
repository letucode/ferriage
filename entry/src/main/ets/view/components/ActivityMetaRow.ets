import { AppTheme, AppType, formatRelativeTime } from '../../common/Theme';
import { ActivityEntry, CloudAccount, createEmptyAccount, createEmptyActivity } from '../../model/Models';
import { AvatarBubble } from './AvatarBubble';

/** 动态元信息行：类型图标、操作者头像、内容、对象名与相对时间 */
@Component
export struct ActivityMetaRow {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop entry: ActivityEntry = createEmptyActivity();

  /** 活动类型图标 */
  private iconOf(): Resource {
    const type: string = this.entry.type.toLowerCase();
    if (type.indexOf('delete') >= 0) {
      return $r('app.media.ic_trash');
    }
    if (type.indexOf('favorite') >= 0) {
      return $r('app.media.ic_star');
    }
    if (type.indexOf('created') >= 0) {
      return $r('app.media.ic_plus');
    }
    if (type.indexOf('changed') >= 0 || type.indexOf('renamed') >= 0) {
      return $r('app.media.ic_edit');
    }
    if (type.indexOf('restored') >= 0) {
      return $r('app.media.ic_refresh');
    }
    if (type.indexOf('share') >= 0) {
      return $r('app.media.ic_share');
    }
    if (type.indexOf('comment') >= 0) {
      return $r('app.media.ic_ft_text');
    }
    if (type.indexOf('calendar') >= 0) {
      return $r('app.media.ic_ft_text_calendar');
    }
    if (this.entry.app === 'files' || type.indexOf('file_') === 0) {
      return $r('app.media.ic_ft_file');
    }
    return $r('app.media.ic_activity');
  }

  /** 活动类型颜色 */
  private accentOf(): ResourceColor {
    const type: string = this.entry.type.toLowerCase();
    if (type.indexOf('share') >= 0) {
      return AppTheme.warning;
    }
    if (type.indexOf('comment') >= 0) {
      return '#7A5AF8';
    }
    if (type.indexOf('delete') >= 0) {
      return AppTheme.danger;
    }
    if (type.indexOf('file_') === 0 || this.entry.app === 'files') {
      return AppTheme.accent;
    }
    return AppTheme.success;
  }

  /** 是否单独展示对象名（避免与标题重复） */
  private showObjectName(): boolean {
    if (this.entry.objectName.length === 0) {
      return false;
    }
    if (this.entry.subject.indexOf(this.entry.objectName) >= 0) {
      return false;
    }
    const index: number = this.entry.objectName.lastIndexOf('/');
    const name: string = index >= 0 ? this.entry.objectName.substring(index + 1) : this.entry.objectName;
    if (name.length > 0 && this.entry.subject.indexOf(name) >= 0) {
      return false;
    }
    return true;
  }

  build() {
    Row({ space: 10 }) {
      Stack() {
        Image(this.iconOf())
          .width(16)
          .height(16)
          .fillColor(this.accentOf())
      }
      .width(30)
      .height(30)
      .borderRadius(10)
      .backgroundColor(AppTheme.inputBackground)

      if (this.entry.user.length > 0 && this.entry.user !== this.account.userId) {
        AvatarBubble({
          account: this.account,
          user: this.entry.user,
          label: this.entry.user,
          avatarSize: 30
        })
      }

      Column({ space: 3 }) {
        Text(this.entry.subject.length > 0 ? this.entry.subject : this.entry.objectName)
          .fontSize(AppType.sub)
          .lineHeight(19)
          .fontColor(AppTheme.textPrimary)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          if (this.showObjectName()) {
            Text(this.entry.objectName)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.accent)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          } else {
            Blank()
          }
          Text(formatRelativeTime(this.entry.timeMs))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }
}
