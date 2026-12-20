# WorkBuddy AI（国际版）macOS 修复说明 · 3.7-alpha1-intl1

本仓库 = 原 3.7-alpha1 工具包 + 国际版 macOS 实机修复。只改脚本，不改补丁数据。

## 修了什么

1. `.internal/wb-patch.sh:616` — `for f in $glob` 按空格分词，`/Applications/WorkBuddy AI.app/...`
   被切成两段 → 国际版所有 `bundle` scope 补丁（闸门/UI 清洗/长文/沙箱）**一个都没打上**。
   改为 `while IFS= read -r f; do … done <<EOF $(compgen -G "$glob") EOF`。
2. `0-一键安装.command` / `6-提示词模式.command` — 只认 `WorkBuddy.app`，国际版找不到就退出。
   加 `WorkBuddy AI.app` / `WorkBuddyAI.app` 候选；按 .app 名派生 `--edition cn|intl`。
3. `1-诊断.command` — 只认 `com.tencent.workbuddy*` Bundle ID；国际版 5.12.5 的 Bundle ID 是
   `com.workbuddy.workbuddy-ai`，直接被过滤掉 → 诊断报"没有找到客户端"。加 `com.workbuddy*`。
   另：新增 `--edition cn|intl` / `--app PATH` 锁定目标；闸门/UI 检测改为按实际注入串匹配。

## 用法

```bash
# 国际版全量（A 通道 + B 通道 + ad-hoc 重签名）
bash .internal/wb-patch.sh --edition intl --channel ab --resign --no-restart

# 只跑诊断
bash 1-诊断.command --edition intl

# 还原
bash 2-还原.command
```

## 实机状态（2026-12-20，macOS 26.7.3 arm64，客户端 5.12.5）

- 通道 A：`ACC_PRODUCT_CONFIG_PATH` → `~/.local/share/WorkBuddyAIPatch/wb-ai-env-config.json`，launchd 持久化
- 通道 B：10 个模板整段替换 + product.json 政策块/块外条款 + JS（长文/闸门/UI 清洗）
- Seatbelt 中和：**未打**（5.12.5 的 bundle 里没有 `generateSandboxProfile`，锚点不存在）
- 验签：`codesign --verify --strict` 通过；`node --check` 通过

## 回滚

`backup/` 是改动前的 4 个脚本原件。整包还原用 `bash 2-还原.command`。
