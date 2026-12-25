import { PageMotion } from '../common/Motion';
import { useRail } from '../common/UiLayout';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { FilesView } from './FilesView';

/** 回收站页：Navigation 路由，复用 FilesView 的 trash 模式 */
@Component
export struct TrashView {
  @State pageOpacity: number = 0;
  @Prop account: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  private pathStack: NavPathStack = new NavPathStack();

  build() {
    NavDestination() {
      Column() {
        FilesView({
          account: this.account,
          mode: 'trash',
          backKey: 'files-trash',
          wide: useRail(this.windowWidth),
          topInset: this.topSafeArea,
          bottomInset: this.bottomSafeArea + 8,
          onModalChange: (open: boolean): void => {
          },
          onExitMode: (): void => {
            this.pathStack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .backgroundColor(Color.Transparent)
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
    })
  }
}
