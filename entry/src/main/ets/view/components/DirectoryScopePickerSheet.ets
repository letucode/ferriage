/**
 * 文件/收藏/媒体共用的目录范围弹窗。
 * 固定使用文件页样式：目录范围、多选文件夹、整个账号、使用此范围。
 */

import { CloudAccount, createEmptyAccount } from '../../model/Models';
import { FolderPickerSheet } from './FolderPickerSheet';
import { Strings } from '../../common/Strings';

@Component
export struct DirectoryScopePickerSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop initialPaths: string[] = [];
  onSelectScope: (paths: string[], scope: string) => void = () => {};
  onCancel: () => void = () => {};

  build() {
    FolderPickerSheet({
      account: this.account,
      title: Strings.text($r('app.string.label_directory_scope').id),
      embedded: true,
      multiSelect: true,
      initialPaths: this.initialPaths,
      rootLabel: Strings.text($r('app.string.backup_whole_account').id),
      confirmText: Strings.text($r('app.string.scope_use_this').id),
      showRootRow: false,
      showScopeRoots: false,
      showCreateFolder: false,
      onSelectScope: this.onSelectScope,
      onCancel: this.onCancel
    })
  }
}
