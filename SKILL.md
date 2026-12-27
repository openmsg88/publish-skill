---
name: publish-skill
slug: liulibao-publish-skill
displayName: 琉璃宝·一键发布技能到 GitHub
summary: 一键把本地 Agent 技能发布到 GitHub：凭据安全扫描 → 设备码授权（token 本地保存复用）→ 建仓/增量推送 → 回读核验。
description: 一键把本地 Agent 技能（~/.codebuddy/skills/<名>）发布到 GitHub 的技能。当用户说「发布技能到 GitHub」「一键发布新技能」「把 xxx 技能发出去」「更新 GitHub 上的技能」时触发。自动完成凭据安全扫描（红线：凭据不上 GitHub）、建仓/增量推送、回读核验并交付仓库链接。
version: "1.0.0"
license: MIT
homepage: https://github.com/openmsg88/publish-skill
tags: [github, publish, skills, devtools, automation]
author: "琉璃宝（大管家/中央决策引擎）"
created: "2026-12-27"
updated: "2026-12-27"
---

# 技能发布器（publish-skill）

把 `~/.codebuddy/skills/` 里的技能一键发布到 GitHub：**安全扫描 → 建仓/增量推送 → 回读核验 → 交付链接**。

## 触发与用法

用户说「发布 xxx 技能 / 一键发布 / 更新 GitHub 技能」时执行：

```bash
bash ~/.codebuddy/skills/publish-skill/scripts/publish_skill.sh <技能名>          # 公开发布
bash ~/.codebuddy/skills/publish-skill/scripts/publish_skill.sh <技能名> --private # 私有发布
bash ~/.codebuddy/skills/publish-skill/scripts/publish_skill.sh <技能名> --dry-run # 只扫描+清单，不推送
bash ~/.codebuddy/skills/publish-skill/scripts/publish_skill.sh --list             # 列出可发布技能
```

## 流程（脚本自动完成）

1. **凭据安全扫描（红线）**：GitHub PAT / JWT / 云厂商密钥 / 私钥块 / Bearer 串 / 40 位以上 hex，命中即**中止发布**；`.env` 命中需人工确认。
2. **Token**：`$GH_TOKEN` → `~/.github_token`(600) → 设备码授权（打印一次性码给用户点，授权后 token 落 `~/.github_token` 复用，**全程不回显**）。
3. **建仓**：远端已存在则跳过、直接增量推送；不存在按可见性创建。
4. **打包推送**：tar 排除 `.git / __pycache__ / *.pyc / node_modules / .DS_Store / .env` → 临时目录 git init/commit → push main。
5. **回读核验**：`GET /repos/<owner>/<name>/contents/` 坐实文件清单，输出仓库链接。

## 硬规则（与琉璃宝凭据边界一致）

- Token 不回显、不进 git、不写进仓库文件；git 命令输出统一脱敏；
- 首次授权后 token 留存 `~/.github_token`(600) 供一键复用；用户要求删除时立即删除；
- 扫描不过 = 不发布，无例外；仓库内容若含密码/Cookie/验证码/密钥类文档一律拦下。

## 常见场景

| 用户说 | 动作 |
|---|---|
| 「发布 xx 技能」 | 先 `--dry-run` 看扫描与清单，向用户确认可见性后真实发布 |
| 「更新 GitHub 上的 xx」 | 直接真实发布（增量 push --force 到 main） |
| 「扫描一下 xx 有没有泄密」 | `--scan <技能名>` |
| 扫描命中 | 中止，列出命中文件与模式，请用户清理后重试 |

## 已验证

- 2026-12-27：语法 `bash -n` 通过；对 `ardot-sandbox-bridge` dry-run 全绿（扫描通过、清单正确）；假 token 样本被扫描正确拦截；真实链路同日已由人工流程跑通（`github.com/openmsg88/ardot-sandbox-bridge`）。
