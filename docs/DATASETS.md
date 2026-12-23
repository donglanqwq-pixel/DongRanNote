# 私有数据集目录

## 数据边界

- 默认数据根是脚本所在的 `ml_workspace/datasets/`，目录协议为 `schema_version=1`；单本与备份容器仍为 v1。
- 容器登记的私有状态保存在 `raw/`：
  - `raw/catalog.json`：参与者映射与登记记录，含本地姓名/别名和原文件名；
  - `raw/participants/<participant>/books/<book>/<role>/<sha256>.<dlnote|dlbackup>`：按摘要寻址的管理副本；
  - `raw/.catalog.lock`：登记期间的排他锁。
- 固定研究输入、逐行来源及已复核目标放在 `processed/<研究集>/`，研究索引放在 `labels/`。派生数据不能仅留在可清理的 `build/` 中。
- `raw/`、`processed/`、`labels/` 均受 Git 忽略并排除于源码交付包；本文档、测试与公共代码不得写入真实姓名、真实文件名或笔迹内容。
- 容器登记工具不写入 `processed/`、`labels/`、训练器、模型或应用代码；研究索引读取器只读文件。

## 私有排除与安全

- `catalog.json` 只存在于被 Git 忽略的 `raw/` 中；公共文档、测试、日志和提交不得包含真实姓名、原文件名、笔迹样本或 catalog 内容。
- 数据根、源文件与目标路径都会拒绝符号链接、junction 和路径穿越；所有写入解析后必须仍位于指定数据根内。
- 管理副本独占创建；catalog 以临时文件加 `fsync` 后原子替换，失败不会丢失旧目录。
- 同目录登记通过 `raw/.catalog.lock` 串行化。锁已存在时失败关闭，不自动清除疑似残留锁。
- ZIP 预检限额与应用容器一致：压缩 128 MiB、展开 384 MiB、单项 96 MiB、最多 20000 项、展开比 1000、manifest 最大 4 MiB。先校验目录再在内存中读取，不向磁盘提取条目路径。
