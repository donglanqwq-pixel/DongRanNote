# Android 同机设备关联

## 当前接线

2026-12-05生产交接已更新：当前 Note 源码消费完整 SDK1.115，同机v7自动关联暂关闭。UI隐藏同机加入及范围管理，根isolate不注册witness relay，runtime在创建profile／key前拒绝local请求，Android私有channel提前返回`local_unavailable`，manifest见证服务`enabled=false`。保留原安装及批准范围，不自动enroll新设备；普通new／join／refresh继续原路径。GS新源码的协议2批准Activity已加入Note，当前尚等新APK和真实可信发行身份合同，不以旧组件存在判断可用。用户2026-12-09要求自动识别本机GS并只确认授权；Windows公开SDK及GS2.0.21+330宿主现已交付，Note自动关联按SYNC_PROVIDER_HANDOFF.md接入；Android/Apple仍有待交付接缝，不能以手填Application ID／加入码充当完成。下文1.50／1.51接线与证据为原阶段保留实现，不能当成当前生产已开放。

同机接口在完整 ConnectedProvider ABI1.50 接入，当前消费基线随正文保护升至 ABI1.51；准确来源保存在 `third_party/globalsend_sdk/origin.json`。原 Windows ABI1.36 双客户端验收作为既有有效证据保留，本轮不重复运行。

- **加入者**：同步设置明确选择“同机加入”，先用系统 HTTPS 验证配置中心并固定实例／issuer，再由 SDK 按可信包名和实际 APK 签名发现见证者。返回地址必须与原中心 origin／prefix／instance 一致。SDK 邀请绑定本安装及其公钥，使用原 Dart center 的 Android Work 完成 `joinSigned`；一次码只在 Java 存活，成功或失败均关闭邀请。
- **可信范围**：连接信息内展示公开发行身份与现有批准，用户确认后按 SDK CAS 保存。新增项必须来自受信发行配置；既有未知项可以保留或移除。范围不授予资料库写入权限，不把已安装 APK 扫描结果当成可信发行配置。
- **见证者**：`NotesLocalEnrollmentService` 只复用仍存活的原 Flutter engine／Dart 执行者。SDK 提供实际 Binder caller，Java 一次 token 保管 caller 和签发结果，根 isolate 仅将 token 转给原 actor。actor 暂停并排空 SDK dispatcher，在管理门内读取原身份快照并调用 Java。探测不续期、不签码；签发先复查范围和设备，再必要续期并签发。凭据不经过 Dart、日志或设置。
- **退出**：token 一次消费、最多 8 笔；超时、执行者缺失或销毁均结束等待。已经开始的 Java 操作按既有身份 worker 排空后，才关闭同一 engine scope 和 KeyStore 借用。Activity detach 不等于 engine 销毁。

冷进程没有原 owner 时返回 `UNAVAILABLE`，不另建 Java center、Flutter engine、设备或同步队列。普通组口令／一次加入码入口继续可用。未实现 `confirmsNotRegistered`；冷缺失不作为“从未登记”的证据。

## 发行身份

当前受信配置仅包含由 Neri 所有者核验的正式版本：

- 名称：Neri vivo
- 包名：`moe.ouom.neriplayer.vivo`
- APK signer SHA-256：`70ba48ad41fc46f30270a7fe86cd057915cc6a15b6a2bc509a1922a632618a67`

Note 当前本机构建使用开发签名，未配置正式发布证书；开发签名不纳入正式白名单。已有 APK 的公开签名证据在 `artifacts/reports/verification/android-local-enrollment/note-signing-metadata.json`。Note 成为可供其他正式 App 信任的发行见证者，仍需维护者确定并核验实际发布 APK 的证书，再分别配置和确认可信范围。
