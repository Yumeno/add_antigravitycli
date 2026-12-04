---
name: ask-antigravity-with-context
description: テキスト、複数の画像・音声・動画・PDF、git diffを添えてAntigravity CLIにレビュー、監査、設計相談を依頼する。Antigravityによるmediaまたはコンテキスト付き確認を明示された場合に使う。
disable-model-invocation: true
allowed-tools: Bash Read Write Grep Glob
---

# コンテキスト付きでAntigravityに質問する

1. ファイル指定、`git diff`、`git diff --staged`、`git log --oneline -20`、security/監査時は変更ファイル一覧も、依頼に必要なものだけを収集する。
2. 秘密情報や無関係な内容を除外する。外部送信の可否が不明なら停止して確認する。
3. UTF-8の一時ファイルに質問、対象説明、原文をまとめる。黙ってsize capを適用しない。
   - mediaはユーザー指定順を保持し、画像・音声・動画・PDF・異種混在を同列に扱う。
4. この `SKILL.md` のディレクトリ（通常 `$CLAUDE_SKILL_DIR`）直下の `scripts/` を絶対パスへ解決し、同梱されたwrapperを単独コマンドで呼ぶ。現在の作業ディレクトリや共通 `$HOME/scripts` を前提にしない。

```bash
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-wrapper.ps1" -Prompt "$ARGUMENTS" -ContextFile "C:/absolute/path/context.txt"
```

複数mediaは絶対pathを1行1件で並べたUTF-8ファイルを作り、`-AttachmentList`で渡す。単一mediaだけなら`-Attachment`も使える。

```bash
bash "<解決したscripts>/antigravity-wrapper.sh" --prompt "$ARGUMENTS" --context-file "/tmp/context.txt"
```

bashでは`--attachment`を必要な数だけ順序どおり反復する。

5. 回答と失敗sentinelを区別し、自身でも指摘を検証する。`[ANTIGRAVITY_DENIED_ACTIONS]` 行は承認の要るtool(シェルコマンド等)が非対話実行で自動拒否されたことを示す。回答があれば拒否工程を併記し、回答が空で失敗したら「toolを使わずコンテキストだけで答える」を指示に加えて再実行する。
6. 自分が作った一時ファイルだけを削除する。

wrapperはboolean `--sandbox` を常に有効化するため、sandboxへmode値を渡さない。wrapperはAgent Modeを固定する(既定はDefault。編集とシェルコマンドには承認が必要で、非対話実行では自動拒否されるため、agentのツール操作としては実質的に読み取り専用。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく、承認の仕組みを通るシェルコマンドはどのモードでも拒否される。`antigravity-implement` は accept-edits)。拒否されるのは承認の仕組みを通るものだけで、agyのカスタマイズ(`.agents/hooks.json` など)で設定したコマンドは、承認とは別にagy本体の動作として実行される。このスキルは空の一時ディレクトリで動くので、リポジトリのカスタマイズは対象外になる想定(親ディレクトリの `AGENTS.md` を読まないことは確認済み、hooksの探索は未測定)。ユーザーのグローバル設定(`~/.gemini/config/` など)は読み込まれ得る。オプションは `-AgentMode` / `--agent-mode`(`default` / `accept-edits` のみ)。ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。
順序、MIME、byte数、`probe-verified` / `experimental`を報告し、未検証形式を対応保証済みと表現しない。暗黙変換しない。

編集を許可しない。実装委任には `/antigravity-implement` を明示的に使う。
