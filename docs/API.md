# API 参考

本页记录供应用内部调用与平台桥接使用的稳定入口；更细模型和序列化字段以对应 Dart/Kotlin/Swift 类型为准。

## LibraryRepository

来源：`lib/data/library_repository.dart`。创建后端实例：

```dart
static Future<LibraryRepository> open({KeyValueStore? store})
```

常用方法：

```dart
Future<Notebook> createNotebook(String title, {
  String? folderId,
  PageBackground? background,
  double? width,
  double? height,
})
Future<void> saveNotebook(Notebook note, {
  int? expectedRestoreEpoch,
  Notebook? expectedPrevious,
})
Future<void> flush()
Future<void> flushOrThrow()
Future<Uint8List> exportNative(String id)
Future<Uint8List?> prepareNoteDragArchive(NotebookCatalogEntry entry, {
  required bool Function() shouldContinue,
})
Future<Uint8List> exportNotebookSnapshot(Notebook snapshot)
Future<Uint8List> exportBackup()
Future<Notebook> importNative(Uint8List bytes, {String? folderId})
Future<List<Notebook>> importNativeBatch(List<Uint8List> files, {String? folderId})
Future<BackupSummary> restoreBackup(Uint8List bytes, {bool replace = false})
Future<BackupSummary> restoreBackupBatch(List<Uint8List> files, {bool replace = false})
Future<void> restorePreviousBackup()
Future<int> collectUnusedAssets({Iterable<String> retainedAssetIds = const []})
Future<void> setLibraryBackground(Uint8List? bytes, {
  String filename = 'background',
  String mimeType = 'application/octet-stream',
  int? expectedRestoreEpoch,
  bool useBundledDefault = false,
})
```

保存失败不得当作成功；关闭或生命周期切换时用 `flushOrThrow()` 确认待保存写入已提交。`expectedRestoreEpoch` 隔离替换恢复前的旧编辑器。`exportNotebookSnapshot()`导出内存中的快照，不会将其伪装成已保存。调用 `collectUnusedAssets()` 前必须先完成保存并关闭编辑器，或提供撤销历史仍引用的 `retainedAssetIds`。

`prepareNoteDragArchive()` 只供 Web dragstart 之前的预备读取使用。读取和压缩不占用笔记库读写队列，也不填充编辑缓存；只在交付结果前串行核对目录版本。悬停目标或笔记库版本变化时丢弃正在准备的结果（返回 `null`）。原生投放接收方实际取文件时继续走 `exportNative()`。

`setLibraryBackground()` 接收已经验证可解码的图片原件；`null` 关闭背景，`null, useBundledDefault: true` 恢复内置图片。资源与 `libraryBackgroundAssetId` 设置在一次提交中发布，过期的恢复代次拒绝写入；替换后的旧图由资源维护回收。背景资源属于完整备份，不属于单本笔记。

批量归档在调用时即进入同一串行队列；全部解码后一次性合并提交，后发写入和 `flush()` 不得越过解码。单档入口复用单元素批次。多备份替换只生成一份整轮前的恢复副本，并只增加一次 restore epoch；多档返回汇总的输入数量及最早源创建时间，不表示去重后的新增数量。

## 打开目录与笔记

应用入口用 `LibraryRepository.openCatalog()`；用 `queryCatalog()` 查询含可见页数的目录条目，用 `loadNotebookCover(id)` 获取真实首页，编辑前 `await loadNotebook(id)`。在此模式下，`notebooks` 和 `notebook(id)` 只返回已经完整加载的模型。需要一开始就取得全部笔记的调用方可继续用 `LibraryRepository.open()`。

## 编辑器自动保存

`lib/data/notebook_autosave.dart` 的 `NotebookAutosave(save:, onErrorChanged:)` 只合并编辑器中间状态，不替换仓库的显式写入队列。

```dart
void schedule(Notebook note)
bool get hasPendingChanges
Future<void> settle()
Future<void> flush()
```

`schedule()` 保留至多一个执行中的版本和一个最新待写版本；模型及原始采样不重新复制或量化。采用首次未保存编辑满 2 分钟或累计 64 次编辑事务的上限，先到者触发；笔尖移动不计数。关闭笔记、进入后台、可等待的应用退出和备份不等待阈值。`settle()` 等待执行中的版本及其间进入的最新版本，已报告的保存失败仍保留；`flush()` 在此基础上抛出保存错误，适用于关闭和普通导出。失败后不空转重试；再次 `schedule()` 当前模型即可重试。`onErrorChanged(null)` 表示一次保存成功，不代表队列一定为空；关闭判断使用 `hasPendingChanges` 并等待 `flush()`。

编辑器内嵌设置通过 `SettingsScreen.beforeLibraryOperation` 提供保存屏障。备份、恢复及完整性检查先进入 busy 状态，再等待该回调；失败中止操作并保留当前编辑。单独打开设置的调用者可省略此回调，不改变仓库显式操作的原有顺序。

## 分块后端与自动快照

`PageBlockStore.open(backing, {snapshots, now})` 保持已有 `KeyValueStore` 的目录及资源入口，新增 `PageModelStore.commitPages()` 和 `PageModelReader.readPage()`。自定义注入的原始后端继续遵循字节接口；平台默认工厂负责接入分块层。`StoreReadValidation.validateRead()` 在完整初始载入结束时验证目录代际。

正式平台工厂使用 `AutomaticSnapshotPolicy.standard`：有变更时以至少 15 分钟为采集下限，每本最多 20 份，以“近密远疏”保留历史；起始版本和最新 4 份优先保留，较早版本自适应稀疏。`retainedIndices(timestamps)` 返回按提交顺序保留的索引，按真实时间覆盖选择，而非截取最新 20 项。自定义后端可通过 `AutomaticSnapshotPolicy(interval:, maxPerNotebook:)` 指定策略，数量为 `null` 表示不自动清理；直接调用 `PageBlockStore.open()` 而未配置策略时不自动创建。历史记录与笔记提交同批发布，接口没有手动创建方法：

```dart
bool get supportsAutomaticSnapshots
Future<List<NoteSnapshotInfo>> noteSnapshots(String id)
Future<void> restoreNoteSnapshot(String noteId, String snapshotId)
```

列表按最新在前排列。恢复保留当前笔记的所在文件夹、收藏及置顶状态，替换标题和页面；当前已保存版本自动保护，成功后递增 restore epoch。存在未保存编辑时拒绝恢复；资源缺失或校验失败时不修改当前笔记。

## 安全归档

来源：`lib/data/safe_archive.dart`。`SafeArchiveCodec.encode(LibrarySnapshot snapshot, {required bool backup})` 编码版本 1 ZIP；`decode(Uint8List bytes, {bool? expectBackup})` 完整校验后返回快照与摘要。`ArchiveLimits` 默认限制：压缩档 128 MiB、总展开 384 MiB、单条目 96 MiB、20,000 条目、膨胀比 1000。单页最多 2,000,000 个采样点，与页面存储一致。全库按每点 6 个双精度数单独核算采样数据量，不能超过总展开预算（默认 8,388,608 点）。直接导出、缓存组装和恢复执行相同规则。用旧版恢复累计超过 2,000,000 点的备份时，需先升级接收端。

## 编辑器选区与定向插入

来源：`lib/core/editor_controller.dart`。跨页选择以页面地址为准：

```dart
bool get hasSelection
Map<String, Set<String>> get selectionByPage
Set<String> selectionForPage(String pageId)
List<NoteObject> get selectedObjects
void selectLassoAcrossPages(List<Offset> documentPolygon, {
  bool additive = false,
  Set<String>? allowedPageIds,
})
({String pageId, String objectId, NoteObject object})?
  resolveSelectionObject(String viewId)
void addObjectsToPage(String pageId, List<NoteObject> objects, {
  bool select = false,
  String label = '添加对象',
})
```

`selection` 仅返回当前页对象 ID；判断整份文档是否有选区使用 `hasSelection`。`selectedObjects` 将其他页面选中对象转换为当前焦点页坐标，可能带临时视图 ID；其 ID 和位置只能交给控制器的对象编辑接口，不能直接写入 `NotePage.objects`。`resolveSelectionObject()` 返回对应的当前真实存储对象及页面地址，目标不存在时返回 `null`。

`addObjectsToPage()` 接收目标页局部坐标，不切换焦点或视口；`select: true` 将选区替换为该页新增对象。不存在的目标页及重复页内 ID 会拒绝；可在已有编辑事务内与替换组合。原 `addObjects()` 仍向当前页添加。

`lib/ui/note_canvas.dart` 的 `placeInsertedImage(object, {anchor, pageId})` 按目标纸张尺寸和当前视口计算初始图片几何；省略 `pageId` 时使用当前页，锚点为目标页坐标。批量替换通过视图 ID 解回真实目标，首张替换、其余定向加入目标页，一次事务提交；异步裁剪期间焦点或目标改变时拒绝提交。

## 输入仲裁 API

`lib/core/interaction.dart` 的 `InteractionCoordinator` 提供 `handleDown(PointerSample, {bool dragSelection = false})`、`handleMove(PointerSample)`、`handleUp(PointerSample, {List<PointerSample>? completeStylusSamples})`、`handleCancel(int, {Duration? timeStamp})`、`cancelAll()`、`requestUndo()`、`requestRedo()`。这些是编辑器内部输入仲裁入口；它们不是平台 MethodChannel 合约。

单接触的 `tap` 可由移动、放大镜和禁用工具发出，供画布关闭空白处选区；这些工具的拖动不产生编辑事务，导航或多指接管不产生此单击。编辑工具开始于空白处时先清除选区并继续同一次输入；取消或第二指接管恢复该预览清除的选区，不覆盖随后明确设置的选区。

`completeStylusSamples` 仅供当前拥有指针的触控笔书写事务使用；校验所有样本的归属、数值及时间顺序后，原子替换终结路径再提交一次。历史点不通过拒绝迟到输入的 `handleMove` 逐点回放，普通输入调用不变。`NoteCanvasState.settleEditorInput(editor)` 等待该编辑器各画布已抬笔的历史读取；保存、导出、备份和离开路由先等待此屏障。仍在接触的未完成预览继续遵循取消合同。
## 完成态笔迹精简

`InkCompaction.compact(NoteObject)` 只精简完成的 Ink。首尾、原始包围盒及变换不变，保留点的六字段原样保存。比较共享平滑折线对应相位的位置及笔尖，当前位置误差上限为 0.12 文档像素、笔宽／笔尖误差 0.04，压力 0.01、倾角 0.01 弧度、方向圆周角 0.02 弧度，候选原时间插值误差 1 ms。容差按评估时的对象缩放折回局部坐标，不承诺随后任意放大仍有相同屏幕像素误差。

每笔最多 2048 原始点、32768 候选比较及 4096 平滑显示点；在生成显示网格前检查预算，最多三轮修正。短笔、铅笔颗粒、逆序时间、超预算及不满足误差的笔迹保留原序列，不放宽容差换取删点率。`inkCompacted` 表示该序列已评估一次，随 JSON 与分块保存；真正替换 points 才清除，物理编码拆分重组显式保留。`compactNotebookInk()` 在单本导入完整校验后、原子提交前协作执行，每约 4 ms 在笔画边界让出执行。六个采样字段、笔刷及缩放一致的副本可共享同一不可变序列（包括未删点的结果），各自保留 ID、位置和其他属性。备份恢复与通用 decoder 不精简。

## 笔迹接触几何

`lib/core/ink.dart` 的 `inkSegmentContactIntervals(a, b, c, d, radius)` 返回线段 `a..b` 与 `c..d` 半径胶囊相交的参数区间 `(start, end)`，参数位于 0–1。输入为有限的文档坐标及非负半径；返回至多三个可重叠区间，调用方可逐项使用或合并。普通橡皮与智能涂划的接触判断复用同一连续线段几何；智能涂划中的接触半径仅用于确认归属，不扩大最终删除区域。

`eraseScribbleInk(objects, path, {index})` 返回 `InkEraseResult`。`aborted=true` 表示关键几何未能可靠求解或已超出安全预算：`changed=false`，`objects` 保持原输入，不能按普通未命中继续合并其他页的删除。`EditorController.eraseScribbleAcrossPages()` 在任何子路径中止时丢弃整轮暂存修改，不新增撤销记录。普通橡皮返回的 `aborted` 默认为 `false`。

## 原生平台通道

所有桥为私有应用接口，需与对应 Dart 和原生端实现保持一致。

| Channel | Dart 调用/消息 | 作用与边界 |
| --- | --- | --- |
| `lightweight_notes/files` | Android/iOS/Windows：`getPendingFiles`、`clipboardImage`、`clipboardRevision`、`clipboardContent`、`capabilities`、`writeClipboard`；iOS另有 `composePdf`；原生推 `incomingFiles`、`incomingFileError` | 收系统文件和按用户操作读写剪贴板。框选截图以 PNG 写入：Android 通过 FileProvider 提供可读 URI，iOS / iPadOS 使用系统粘贴板的 `public.png`。Android限制 URI、类型、队列及字节；Web使用浏览器文件/剪贴板API。`capabilities` 报告 `composePdf`、`clipboardImage`、`openIn` 可用状态。 |
| `lightweight_notes/pencil` | `capabilities`、`showToolSwitch`、`hideToolSwitch`；原生推 `doubleTap` | iOS返回系统 Pencil API/偏好能力；返回能力不保证笔型号实际支持双敲。切换提示传入 Lucide `codePoint`、无障碍 `label`、`dark`，返回是否由原生呈现。 |
| `lightweight_notes/pencil_samples` | `claimStroke`、`previewStroke`、`takeStroke`、`discardStroke` | iOS 被动收集 UIKit coalesced Pencil 历史；只对已接受的书写笔事务增量预览并读取完整终结批次，不拥有工具栏或多指手势。 |
| `lightweight_notes/drop` | `enable`、`disable`、`armDrag`、`disarmDrag`；Android/Windows可用 `beginArmDrag`；原生推 `dropBegin`、`dropBatch`、`dropError` 与 `localDrag`，按需请求 `prepareDrag` | 原生系统拖放，共用接收、位置和内容契约。并发请求同一拖动文件时共用一次读取；完成后不缓存完整文件，失败可重试。 |
| `lightweight_notes/dialogs` | `show` | iOS UIKit 文本/确认对话框；返回 handled/value，取消与桥不可用不应被解释为用户确认。命令菜单由 Flutter 公共菜单提供，不走原生桥。 |
| `lightweight_notes/ocr` | `capabilities`、`recognize` | Windows系统OCR／Apple Vision的私有薄桥，不携带或下载识别引擎及模型。系统无可用能力时报告不可用，缺少通道时Dart同样返回不可用。 |

`SystemOcr.capabilities()` 返回识别语言与可接受的图像长边上限。`recognize(bytes, {language})` 接收最多16MiB的编码图像，返回解码像素尺寸、逐行文本和词／字形范围；`bounds=[x,y,width,height]` 以原始解码图像左上角为原点，不含纸面或视口变换。生成的PNG可直接与纸面光栅坐标对应；桥本身不应用EXIF旋转、不改写原图。Windows在同一个持久MTA工作线程执行，Apple在串行后台队列执行；Dart同执行者内各实例共用串行调用链，空闲时释放排队尾标记。系统错误与正常“不可用”分开处理，失败不阻断后续调用。

`NoteOcrIndex.read` 在搜索时将笔迹、图片及无文字层PDF交给现有页面绘制器，最长边不超过2048和系统限制、倍率不超过2；不重复识别已有文本框及PDF文字层。返回UTF-16位置对应的纸面字形／词框。`NoteSearch`先完成所有普通结果，再逐页补充 `NoteSearchSource.ocr`，慢识别不阻塞后页普通结果。已提交页使用 `ocr/page/...` 派生缓存，绑定页面根、相关资源版本、恢复代次及系统能力；编辑中页仅使用至多6份结果的内存缓存，弱引用页面，不保管像素或笔迹副本。取消、目录版本改变、资源变化或整库恢复使迟到结果失效；缓存损坏后重建，派生缓存清理保留现有页条目并移除孤儿。

Windows 的 `lightweight_notes/window` 提供 `ready`。关主窗口时先请求 Dart `prepareToClose`，保存所有编辑器并落盘。若保存失败或 10 秒内未完成，窗口保留，当前编辑仍可继续，迟到的结果不能进入下一阶段。只有当前请求保存成功，原生才调用 `closeSync` 等待后台收尾，然后退出。此阶段不沿用保存倒计时；正常退出保留身份和原队列。`files.writeClipboard` 接收 `{token,text,png}`，返回本次写入时捕获的系统剪贴板序号；`clipboardContent` 返回相应序号和 ownerToken，图片 map 使用 `{name,data}`。拖放消息图片字段仍使用 `bytes`，不与 IncomingFile 混用。Windows OLE 文件请求采用惰性提供方，类型查询不触发笔记导出。 Windows 的库卡片向原生源传递既有12px防抖阈值，鼠标与笔直接拖动，触摸保留拿起／菜单时序；单对象拖出仍需静止约2秒。触摸及笔的指针流未被提升为鼠标时，在系统提供接口的Windows11上调用 [ConvertPrimaryPointerToMouseDrag](https://learn.microsoft.com/en-us/windows/win32/winmsg/winuser/nf-winuser-convertprimarypointertomousedrag) 后交给同一个OLE会话，不合成输入。旧系统缺少该接口且未提升指针流时的触摸／笔拖出仍需单独验收。

Android 拖入和拖出使用独立的后台线程。接收方持续读取时可以继续传输；连续 15 秒无写入进展时关闭拖出管道并报告错误，避免占住后续投放。

iPad 的拖入类型协商与导入忙状态分离：上一批接收中仍可识别下一次会话的支持类型，位置更新暂报禁止放下；`dropBatch` 的 Dart 回执到达后解除忙状态，后续位置更新恢复接收。忙状态覆盖原生 provider 读取和 Dart 图片校验、资源入库及文档插入，切换接收路由使旧回执失效。

`claimStroke({device, downMicros})` 按本进程 UIKit touch 身份及落笔时间精确匹配，返回 `{status, epoch, token, liveSamples}`；缺失或歧义不按最近笔画猜测。身份值不持久化或写日志。此映射需随 Flutter engine 输入转换实现核对。

`previewStroke({epoch, token, offset})` 从已领取笔画的点游标起返回至多 1024 个新增样本（同一 epoch/token/offset、Float64List samples 和 more）。该读取不消费原始记录。每笔最多一个进行中的增量请求；返回时若已取消或换笔，丢弃迟到回包。新笔即时显示首点并沿用自身的采样流，不等待上一笔完成保存。

`takeStroke({epoch, token})` 消费终结批次，返回 `status`、同一 `epoch/token`、`downMicros/endMicros`、`terminal`（`ended/cancelled`）、`estimatedPropertiesPresent`、`sampleCount` 及 `Float64List samples`。每点六列依次为 Flutter view 物理 X/Y、系统启动以来微秒、归一化压力、倾角和方向。Dart 按落笔时画布变换与 DPR 转到文档坐标。采样为 UIKit 实际返回的历史，不含预测点；估算属性不解释为最终硬件测量。

单条历史最多 262144 点，最多保留 32 条已结束未领取记录；已领取记录由 `takeStroke/discardStroke` 释放。超限、无效或缺失历史明确返回不可用，不将截断数组标为完整。读取失败保留原 Flutter 笔画并提示历史读取失败；原生取消、切页、系统取消或销毁后禁止迟到提交。`discardStroke` 幂等，活动记录后续事件不能使已丢弃 token 复活。后续画布指针序列在读取期间按序排队；首点立即显示；随后 previewStroke 按游标读同一 UIKit 记录，takeStroke 封存全笔，不追加 Flutter 抬笔坐标。橡皮及对象移动保持原有逐点副作用链路，不以替换终结数组冒充补做中途操作。
`getPendingFiles` 返回 `IncomingFile` map 列表，消息交付通过事件通知与主动 drain 配合；不要把传入路径解释成任意文件系统访问。`composePdf`仅为 iOS 能力；Android明确不支持该原生底稿合成，Dart导出路径按平台降级。

`NativeFiles.clipboardRevision()` 只读原生版本元数据，不读旧剪贴板正文；iOS 使用 `changeCount`，Android 使用描述时间戳及变化计数，无法取得版本时返回 `null`。`readClipboard({internalToken})` 返回同一次读取的 `ClipboardContent`；`ownerToken` 是 Web 专属的可选字段，原生端不返回，原生 clipboardContent map 的 `revision` 对应 `ClipboardContent.revision`；独立 `readRevision()` 元数据调用的结果保存在 `_CopyStamp.systemRevision` 供后续比较，只有 Web 用 `ownerToken` 验证同会话复制。原生返回 map 的 `image` 为 `{name, data}`，版本在读取期间变化时返回 `clipboard_changed` 错误。文字上限 10 万 UTF-16 码元，图像上限 64 MiB／2400 万像素，Android 还受设备传输预算限制。原生编码图片优先保留原字节，只有 UIKit 图像对象才转为方向归一的 PNG。

Web 以一次 `navigator.clipboard.read()` 获取格式，图片优先于伴随 URL 文字；自有 HTML 身份及当前内容均一致时，恢复同会话的可编辑对象。文字必须与本次复制一致且没有新图片；图片须通过发布时 PNG 的内容完整性摘要校验，当前 HTML 只含相同 PNG 且没有新增文字或元素。HTML 头部检查限 4 KiB，匹配后完整图片 HTML 限 24 MiB；重编码或无法确认时使用当前系统图片，不恢复旧对象。Web 复制在用户动作中立即启动 `ClipboardItem` 写入，PNG 渲染通过 Promise 延后，避免丢失用户激活；不预读旧系统内容。可等待的关闭流程先完成复制，浏览器关闭检查也包含待复制状态。`ClipboardUnavailableException` 表示没有读取能力，既有应用内剪贴板仍可使用；权限拒绝及读取失败保持显式异常。旧 `pasteImage()` 入口仍可供只读图像的调用者使用。`dispose()` 后新请求和迟到结果均被拒绝。

UIKit 文本/确认弹窗使用 `.alert`，由动作回调完成或取消；不得替换 `UIAlertController` 内部的 `presentationController.delegate`。应用命令菜单和工具选择统一使用 Flutter 公共菜单样式，不调用原生 `menu`；原生 dialogs 桥只提供 `show`。原生请求恰好返回一次，关闭动画完成后才释放当前请求。

iOS 在 `performDrop` 内对可识别的 provider 发起请求，在临时文件 URL 回调返回前读取。落点确认和 provider 读取均成功后向同一个 `receiver` 提交有序批次。Android 读取系统为当前拖动授予权限的 `content://`，读取完释放。图片、文字和 PDF 是两个接收位置共用的类型，`.dlnote` 只进笔记库。原生拖出的文件按目标请求生成；本地落点直接提交移动，不二次导入文件。

## Web 外部拖放

`lib/platform/external_drop.dart` 选择平台实现。笔记库和编辑器各校验自身路由与落点；`documents: true` 仅由笔记库使用。`dispose()` 移除监听、取消下载并禁止迟到回调。`onBegin` 绑定导入目标，`onDrop` 一次接收有序批次。Web 批次先保留文件顺序，再附加独立纯文字，合计最多 8 项；有 HTML 或链接描述时，不把它的纯文字替代形式重复导入。

Web 在 capture 阶段拦截外部 offer 的浏览器默认导航，内部笔记 MIME 不拦截。`drop` 内同步捕获文件与文本，依次使用文件、HTML 中明确的图片源、纯文字；伴随图片的 URL 文字不重复导入。相对图片源使用源文档已经解析的 URI 列表，映射含糊时拒绝，不以当前页面地址猜测。

图片限额与原生拖放一致，同地址的多个图片仍分别计数。远程图片只通过浏览器的 CORS fetch 读取，`credentials: omit`，流式计量；头部拒绝、超限或释放均中止请求。HTML 在未挂载模板中提取图片字段，不执行或挂载片段，普通链接不自动下载。

## 纸张模板

`PaperStyle` 保存普通纸张的 `width/height/kind/color/theme`，不包含媒体引用。`Notebook.newPageStyle` 为可选的新页模板；应用默认值位于设置 `defaultPaperStyle`。`createNotebook()` 未显式传入的参数取应用默认值，并把选定模板写入新笔记。

`EditorController.applyPaperStyle(style, scope: PaperStyleScope.currentPage/allPages/newPages)` 分别更新当前页、全部现有页或新页模板；每次调用是一条可撤销操作。`newPages` 同时更新未使用的自动尾页，不改变其 ID 或自动标记。调用方在替换媒体底稿前负责确认。

`showNoteDialog(..., anchor: sourceRect, toolbar: toolbarRect, axis: toolbarAxis)` 使用公共工具栏展开模板；无锚点的普通调用保持原对话框行为。调用方提供真实源按钮边界，不能使用鼠标在背景容器中的位置作为锚点。

`NoteGlassSurface` 未传 `reveal` 时，模糊进度跟随最近的公共显隐动画或弹出路由。显式传入 `reveal` 时，由该值控制本层模糊和透明度：`0` 隐藏，`1` 完整显示，中间值使用 `σ = 30 × reveal`。

## 纸张显示与文件交付

`PageBackground.theme` 保存纸张亮暗显示，`pdfBrightnessInverted` 保存 PDF 明度反转；原始颜色及媒体资源不改写。`EditorController.togglePageTheme()` 对当前页形成一次可撤销事务。`PaperRenderOptions` 按 HSL 明度派生可读笔迹，近中性色纸张采用冷灰配对，图片对象／图片底稿保持原样。`MediaService.backgroundKey/background/loadBackground(..., pdfLightness:)` 将 PDF 明度变体隔离在同一有界队列与缓存内；显示可受预算限制，保真导出超预算报错。

`ExportOptions.paperTheme/adaptInkLightness/adjustPdfBackground` 对应导出显示；`ExportPreferences` 保存这些选项，不保存文件名、页码及分享／保存操作方式。`ExportPreview` 只展示一页，150 ms 合并连续修改，渲染与解码单任务，旧结果不可覆盖新选择。

`FileDeliveryActions.prepare(bool share)` 返回 `PreparedNoteFile(bytes,filename,mimeType)`，空值表示取消或仍需修正输入。组件保持来源按钮，准备完成后才测量其当前可见边界并调用 `shareNoteFile`，系统返回后仍可继续操作；卸载来源后不发起迟到交付。`showFileDeliveryDialog` 为可编辑笔记、恢复副本及完整备份复用同一动作。错误恢复副本直接读取内存，不以原存储写入成功为前提。
