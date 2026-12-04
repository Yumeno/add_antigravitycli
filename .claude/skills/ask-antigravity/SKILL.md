---
name: ask-antigravity
description: Antigravity CLIに設計判断やバグ調査のセカンドオピニオンを求める。ユーザーがAntigravityへの問い合わせを明示した場合に使う。
disable-model-invocation: true
allowed-tools: Bash Read
---

# Antigravity CLIに質問する

`$ARGUMENTS` を質問として使う。この `SKILL.md` のディレクトリ（通常 `$CLAUDE_SKILL_DIR`）直下の `scripts/` を絶対パスへ解決し、OSに合う同梱wrapperを単独コマンドで実行する。現在の作業ディレクトリや共通 `$HOME/scripts` を前提にしない。

```bash
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-wrapper.ps1" -Prompt "$ARGUMENTS"
```

```bash
bash "<解決したscripts>/antigravity-wrapper.sh" --prompt "$ARGUMENTS"
```

失敗sentinelを回答として扱わない。`[ANTIGRAVITY_DENIED_ACTIONS]` 行は承認の要るtoolが非対話実行で自動拒否されたことを示し、回答が空で失敗したら「toolを使わず知識だけで答える」を指示に加えて再実行する。成功時は「Antigravity CLIの回答」として提示する。wrapperはboolean `--sandbox` を常に有効化するため、sandboxへmode値を渡さない。wrapperはAgent Modeを固定する(既定はDefault。編集とシェルコマンドには承認が必要で、非対話実行では自動拒否されるため、agentのツール操作としては実質的に読み取り専用。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく、承認の仕組みを通るシェルコマンドはどのモードでも拒否される。`antigravity-implement` は accept-edits)。拒否されるのは承認の仕組みを通るものだけで、agyのカスタマイズ(`.agents/hooks.json` など)で設定したコマンドは、承認とは別にagy本体の動作として実行される。このスキルは空の一時ディレクトリで動くので、リポジトリのカスタマイズは対象外になる想定(親ディレクトリの `AGENTS.md` を読まないことは確認済み、hooksの探索は未測定)。ユーザーのグローバル設定(`~/.gemini/config/` など)は読み込まれ得る。オプションは `-AgentMode` / `--agent-mode`(`default` / `accept-edits` のみ)。ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。モデル名はユーザーが指定した場合だけ渡す。ファイルやdiffを送る場合は `/ask-antigravity-with-context` を使う。
