---
name: ask-antigravity-with-context
description: テキスト、複数の画像・音声・動画・PDF、git diff、git logなどのコンテキストを添えてAntigravity CLIにレビュー、監査、設計相談を依頼する。ユーザーがAntigravityによるmedia確認や、ファイルパス・diff・security・監査と併せた質問を明示した場合に使う。
---

# コンテキスト付きでAntigravity CLIに質問する

送信対象をユーザーの依頼に必要な範囲へ限定する。秘密情報、認証情報、無関係なファイルを含めない。

## 手順

1. 対象を決める。
   - ファイルパス指定: そのファイルを読む。
   - `review` / `レビュー` / `diff`: `git diff` と `git diff --staged` を確認する。
   - `security` / `セキュリティ` / `監査` / `audit`: diffと変更ファイル一覧を確認する。
   - `log` / `履歴` / `history`: `git log --oneline -20` を確認する。
   - media指定: 指定された全ファイルをユーザーの順序どおり保持する。画像だけと仮定せず、音声・動画・PDF・異種混在を同列に扱う。
2. 外部サービスへ送信すべきでない内容が見つかったら停止し、ユーザーへ対象除外または許可を求める。
3. 質問、対象の説明、必要な原文をUTF-8の一時ファイルへまとめる。正常ワークロードを黙って切り詰めない。大きすぎる場合は警告し、分割方針を示す。
4. この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決し、同梱されたwrapperを単独コマンドで実行する。現在の作業ディレクトリや共通 `$HOME/scripts` を前提にしない。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-wrapper.ps1" -Prompt "レビューしてください" -ContextFile "C:/absolute/path/context.txt"
```

複数mediaの場合は、絶対pathを1行1件で並べたUTF-8ファイルを作り、`-AttachmentList`で渡す。単一mediaだけなら`-Attachment`も使える。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-wrapper.ps1" -Prompt "順番に比較してください" -AttachmentList "C:/absolute/path/attachments.txt"
```

```bash
bash "<解決したscripts>/antigravity-wrapper.sh" --prompt "レビューしてください" --context-file "/tmp/context.txt"
```

```bash
bash "<解決したscripts>/antigravity-wrapper.sh" --prompt "順番に比較してください" --attachment "/path/first.png" --attachment "/path/second.wav" --attachment "/path/third.mp4"
```

5. 失敗sentinelは回答と区別する。`[ANTIGRAVITY_DENIED_ACTIONS]` 行が出た場合は、agentが承認の要るtool(シェルコマンド等)を使おうとして非対話実行のため自動拒否されたことを意味する。回答があっても「拒否された工程がある」と併記し、回答が空で失敗した場合は指示に「toolを使わずコンテキストだけで答える」を加えて再実行する。成功時はAntigravityの指摘と自身の検証結果を分けて提示する。
6. 作成した一時ファイルだけを、絶対パスと対象範囲を確認して削除する。

wrapperはAntigravity CLIのboolean `--sandbox` を常に有効化する。sandboxへmode値を渡そうとしない。wrapperはAgent Modeを固定する(既定はDefault。編集とシェルコマンドには承認が必要で、非対話実行では自動拒否されるため、agentのツール操作としては実質的に読み取り専用。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく、承認の仕組みを通るシェルコマンドはどのモードでも拒否される。`antigravity-implement` は accept-edits)。拒否されるのは承認の仕組みを通るものだけで、agyのカスタマイズ(`.agents/hooks.json` など)で設定したコマンドは、承認とは別にagy本体の動作として実行される。このスキルは空の一時ディレクトリで動くので、リポジトリのカスタマイズは対象外になる想定(親ディレクトリの `AGENTS.md` を読まないことは確認済み、hooksの探索は未測定)。ユーザーのグローバル設定(`~/.gemini/config/` など)は読み込まれ得る。オプションは `-AgentMode` / `--agent-mode`(`default` / `accept-edits` のみ)。ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。

wrapperが表示する順序、MIME、byte数、`probe-verified` / `experimental`を報告する。`experimental`を対応保証済みと表現しない。未認識形式を別形式へ暗黙変換しない。

このスキルは読み取りと質問用である。Antigravityへ編集を許可しない。実装委任には `antigravity-implement` を明示的に使う。
