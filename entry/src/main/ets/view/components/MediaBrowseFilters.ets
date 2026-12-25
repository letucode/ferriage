/**
 * 浏览筛选共享实现。
 * 供文件页 / 收藏页 / 媒体页 / 相册页 / 动态页四点菜单复用：四个筛选子面板为同一实现。
 */

import { Strings } from '../../common/Strings';
import { CloudAccount, ShareeItem, createEmptyAccount } from '../../model/Models';
import { OwnerUserFilterSheet } from './OwnerUserFilterSheet';
import { DirectoryScopePickerSheet } from './DirectoryScopePickerSheet';
import { MediaDateSheet } from './MediaDateSheet';
import { MediaTypeFilterSheet } from './MediaTypeFilterSheet';
import { FileTypeSheet } from './FileTypeSheet';
import { ActivityTypeSheet } from './ActivityTypeSheet';

/** 共享筛选面板派发：按 kind 渲染对应的四个浏览筛选面板 */
@Component
export struct MediaBrowseSheet {
  @Prop kind: string = '';
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop folderPaths: string[] = [];
  @Prop dateStartMs: number = 0;
  @Prop dateEndMs: number = 0;
  @Prop datePreset: string = 'any';
  @Prop ownerIds: string[] = [];
  @Prop ownerNames: string[] = [];
  /** 所属用户候选来源：true 从服务器拉取（媒体/相册），false 使用当前文件夹候选（文件/收藏/动态） */
  @Prop fetchFromServer: boolean = true;
  @Prop folderOwners: ShareeItem[] = [];
  /** 日期面板标题（为空时使用「拍摄日期」） */
  @Prop dateTitle: string = '';
  /** 类型面板变体：media（图片/视频）/ file（文件类型）/ activity（动态类型） */
  @Prop typeVariant: string = 'media';
  @Link mediaTypeModes: string[];
  onOwnerToggle: (item: ShareeItem) => void = () => {};
  onOwnerClose: () => void = () => {};
  onOwnerClear: () => void = () => {};
  onFolderSelect: (paths: string[], scope: string) => void = () => {};
  onFolderCancel: () => void = () => {};
  onDateApply: (startMs: number, endMs: number) => void = () => {};
  onDateCancel: () => void = () => {};
  onDatePreset: (preset: string) => void = () => {};
  onTypeToggle: () => void = () => {};
  onTypeCancel: () => void = () => {};

  /** 日期面板标题 */
  private resolvedDateTitle(): string {
    if (this.dateTitle.length > 0) {
      return this.dateTitle;
    }
    return Strings.text($r('app.string.media_filter_date').id);
  }

  build() {
    if (this.kind === 'owner') {
      OwnerUserFilterSheet({
        account: this.account,
        selectedIds: this.ownerIds,
        selectedNames: this.ownerNames,
        folderOwners: this.folderOwners,
        fetchFromServer: this.fetchFromServer,
        onToggleUser: (item: ShareeItem): void => {
          this.onOwnerToggle(item);
        },
        onClose: (): void => {
          this.onOwnerClose();
        },
        onClear: (): void => {
          this.onOwnerClear();
        }
      })
    } else if (this.kind === 'folder') {
      DirectoryScopePickerSheet({
        account: this.account,
        initialPaths: this.folderPaths,
        onSelectScope: (paths: string[], scope: string): void => {
          this.onFolderSelect(paths, scope);
        },
        onCancel: (): void => {
          this.onFolderCancel();
        }
      })
    } else if (this.kind === 'date') {
      MediaDateSheet({
        title: this.resolvedDateTitle(),
        startMs: this.dateStartMs,
        endMs: this.dateEndMs,
        showPresets: true,
        twoLevel: true,
        activePreset: this.datePreset,
        onCancel: (): void => {
          this.onDateCancel();
        },
        onApply: (startMs: number, endMs: number): void => {
          this.onDateApply(startMs, endMs);
        },
        onPresetApplied: (preset: string): void => {
          this.onDatePreset(preset);
        }
      })
    } else if (this.kind === 'type') {
      if (this.typeVariant === 'file') {
        FileTypeSheet({
          selectedModes: $mediaTypeModes,
          onToggle: (): void => {
            this.onTypeToggle();
          },
          onCancel: (): void => {
            this.onTypeCancel();
          }
        })
      } else if (this.typeVariant === 'activity') {
        ActivityTypeSheet({
          selectedModes: $mediaTypeModes,
          onToggle: (): void => {
            this.onTypeToggle();
          },
          onCancel: (): void => {
            this.onTypeCancel();
          }
        })
      } else {
        MediaTypeFilterSheet({
          selectedModes: $mediaTypeModes,
          onToggle: (): void => {
            this.onTypeToggle();
          },
          onCancel: (): void => {
            this.onTypeCancel();
          }
        })
      }
    }
  }
}
