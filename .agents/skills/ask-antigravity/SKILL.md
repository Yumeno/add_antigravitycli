---
name: ask-antigravity
description: Antigravity CLIに設計判断、バグ調査、実装方針などのセカンドオピニオンを求める。ユーザーが「Antigravityに聞いて」「ask-antigravity」など、Antigravity CLIへの問い合わせを明示した場合に使う。ファイルやdiffを渡す場合はask-antigravity-with-contextを使う。
---

# Antigravity CLIに質問する

ユーザーの質問を改変せず、wrapperへ渡す。現在の作業ディレクトリを前提にせず、この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決する。

## 手順

1. 質問が空なら内容を確認する。
2. OSに合うwrapperを、シェル演算子や出力リダイレクトを組み合わせず、単独のコマンドとして実行する。
3. Windowsでは次を使う。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>\antigravity-wrapper.ps1" -Prompt "質問"
```

4. Linux/macOSでは次を使う。

```bash
bash "<解決したscripts>/antigravity-wrapper.sh" --prompt "質問"
```

5. wrapperが返す失敗sentinelをAntigravityの回答として扱わず、呼び出し失敗として提示する。`[ANTIGRAVITY_DENIED_ACTIONS]` 行は、agentが承認の要るtoolを使おうとして非対話実行のため自動拒否されたことを示す。回答が空で失敗した場合は「toolを使わず知識だけで答える」を指示に加えて再実行する。
6. 成功時は回答を「Antigravity CLIの回答」として引用し、必要なら自身の見解との差分を短く補足する。

wrapperはAntigravity CLIのboolean `--sandbox` を常に有効化する。sandboxへmode値を渡そうとしない。wrapperはAgent Modeを固定する(既定はDefault。編集とシェルコマンドには承認が必要で、非対話実行では自動拒否されるため、agentのツール操作としては実質的に読み取り専用。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく、承認の仕組みを通るシェルコマンドはどのモードでも拒否される。`antigravity-implement` は accept-edits)。拒否されるのは承認の仕組みを通るものだけで、agyのカスタマイズ(`.agents/hooks.json` など)で設定したコマンドは、承認とは別にagy本体の動作として実行される。このスキルは空の一時ディレクトリで動くので、リポジトリのカスタマイズは対象外になる想定(親ディレクトリの `AGENTS.md` を読まないことは確認済み、hooksの探索は未測定)。ユーザーのグローバル設定(`~/.gemini/config/` など)は読み込まれ得る。オプションは `-AgentMode` / `--agent-mode`(`default` / `accept-edits` のみ)。ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。

モデルをユーザーが指定した場合だけ `-Model` / `--model` を追加する。モデル名を推測しない。
