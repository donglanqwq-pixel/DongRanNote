# 导出文件使用普通收件合同

## 从原导出面板选择设备

Windows／Android 配置 SDK 身份后，原分享／保存操作旁显示“发送到设备”。先选择组内名册中的具体设备和接收安装，再按当前导出格式、范围和外观生成文件。设备名分组，同设备的 GlobalSend 接收安装优先；名册不表示在线或已授权。

接收方使用普通文件空间 `globalsend.files`。笔记、文件夹和修订同步仍使用 Note 的整库空间，导出文件不作为远端 Note 业务变更应用。接收权限由接收应用确认。

已用独立收件应用 `test.dongrannote.independentreceiver` 运行 ABI 1.118 普通文件合同。Note 只声明 `sendFiles`。双方都无需通过 GS 客户端登录；同设备有多个可收件安装时保留原排序。收件端需要声明并发布 `receiveFiles`，文件提交与落盘凭据仍绑定原目标。

## 复用原 SDK 所有权和持久任务

`NoteFileOutbox` 调用完整 SDK1.51 的 `submitFiles`，使用原 `NativeBatchStore(spaceId: library)`，计划明确为 `fileTransfer`，固定中心实例、组、目标 device／application／installation／space。原 SDK 保管文件并驱动传输、重试、取消和重开恢复；没有新增发送数据库、第二个 center 或网络协议。

源文件只在同步接纳期间放在提供者私有的 `export-staging`。SDK 确认已接纳后释放该临时源；结果不明则保留原字节和请求 ID。查询先 `reconcile`，只有确证原请求不存在才允许按原 ID、字节及接收安装重试。查询失败继续等待核对；已有 queued／received 记录不会因为一次短暂空查询重发。

Windows 与 Android 的附件授权保留真实 Note 来源和原资料库空间；目的应用、安装、设备和目的空间依据该原任务的精确计划核对。接收者可以是 GlobalSend，不再固定为另一个 Note。Java Work 仍借用原 Dart owner。

## 以真实回执显示结果

| 原 SDK 事实 | 界面状态 |
| --- | --- |
| queued | 已排队 |
| received | 对方已接收 |
| applied 且回执字节精确为 UTF-8 `saved:v1` | 已保存 |
| applied 且其他业务回执 | 对方已处理 |
| 原任务已取消且尚未 applied | 已取消 |
| 提交结果待 SDK 对账 | 提交待核对 |

发送侧没有可靠的字节百分比，界面不显示百分比。取消作用于原任务，不删除对方已经保存的文件。关闭面板后 SDK 继续工作；重开读取全部待办与最近20笔完成记录。SDK 未公开原出站文件名的重读接口，历史任务显示文件数及完整唯一请求后缀，避免混淆同一目标的取消对象。
