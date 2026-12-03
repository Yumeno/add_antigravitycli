---
name: antigravity-implement
description: Antigravity CLIを実装担当として起動し、必要に応じて複数の画像・音声・動画・PDFを参照させ、cleanなGitリポジトリを最小権限で編集させて変更を独立検収する。ユーザーがこのスキルまたはAntigravityへの実装委任を明示した場合に限って使う。
disable-model-invocation: true
allowed-tools: Bash Read Grep Glob
---

# Antigravityへ実装を委任する

`$ARGUMENTS` を実装指示として使う。質問やレビューから自動起動しない。

1. 対象は現在の作業ディレクトリのリポジトリ（ユーザーが作業中のプロジェクト）とし、それがGitリポジトリか確認する。委任のためにリポジトリを新規作成しない。
2. `git status --short` がcleanでなければ停止する。stash、reset、checkoutを行わない（同一セッションの2回目以降は下記の継続委任を使う）。
3. `HEAD`、ブランチ、statusを記録する。
4. 変更範囲、禁止範囲、受け入れ条件、テストをUTF-8の一時仕様ファイルへ明記する。agentはシェルコマンド（テスト・ビルド・git）を実行できない前提で書く（非対話実行では自動拒否される。wrapperが `permissions.allow` を空に固定するため、ユーザーのagy設定(`~/.gemini/antigravity-cli/settings.json`)の allow に関係なく拒否される。安全制約テキストで禁止済み）。テストは自分が実行する。
5. commit、push、PR、依存追加、破壊的操作を許可しない。承認回避フラグは使わない(wrapperにも無い)。
6. この `SKILL.md` のディレクトリ（通常 `$CLAUDE_SKILL_DIR`）直下の `scripts/` を絶対パスへ解決し、同梱されたhelperを単独コマンドで呼ぶ。現在の作業ディレクトリや共通 `$HOME/scripts` を前提にしない。

```bash
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/antigravity-implement.ps1" -SpecFile "C:/absolute/spec.txt" -Repo "C:/absolute/repo"
```

複数mediaは絶対pathを1行1件で並べたUTF-8ファイルを作り、`-AttachmentList`で渡す。

```bash
bash "<解決したscripts>/antigravity-implement.sh" --spec-file "/absolute/spec.txt" --repo "/absolute/repo"
```

bashでは`--attachment`を必要な数だけ順序どおり反復する。

7. 成功申告を信用せず、`git status --short`、`git diff --stat`、`git diff` と受け入れテストを自分で確認する。agentの `### Verification Plan` は提案にすぎない。差分を読んでから実行するテストを自分で選ぶ。
10. 継続委任: 1回目は `-Session <リポジトリ外のパス>`（bashは `--session`）を付けて実行する。テストが失敗したら、失敗ログの要点（コマンドと終了コード、失敗テスト名、例外型・ファイル・行番号、期待値と実際値、呼び出し元が追加した受け入れテストならその抜粋、修正を許可するファイル。成功ログ・ライブラリ内部のトレース・ANSI 制御文字・新要件は含めない）と「この失敗だけを直す」旨の新しい仕様ファイルで同じ `-Session` を付けて再実行する。helperはworking treeの変更がセッション記録の範囲内かを確認し、範囲外なら一覧を出して停止する。自分のテスト実行の副産物（`__pycache__` 等）が原因なら一覧を確認して `-AdoptChanges`（`--adopt-changes`）で取り込み、それ以外は取り込まずstashやresetもせず報告する。反復は既定3回まで。終了時に `-Session <path> -CloseSession`（`--close-session`）で削除する。実行中は `<session>.lock` で並行実行を拒否し、異常終了で残ったlockはプロセス停止を確認して手動で削除する。セッションファイルは手で編集しない（改竄検査で拒否される）。`-Session` なしは従来どおりの単発実行。
8. 依頼外変更、秘密情報、生成物、依存追加、危険なコマンド、テスト弱体化を検査し、変更ファイル、テスト結果、残課題を報告する。問題があっても無断で変更を破棄しない。
9. 自分が作成した一時仕様ファイルだけを削除する。

wrapperはAntigravity CLIのboolean `--sandbox` を常に有効化する。sandboxへmode値を渡そうとしない。wrapperはAgent Modeを固定する。このスキルは helper 経由で `accept-edits`(ワークスペース内の読み書きのみ)を指定する。`-AgentMode` / `--agent-mode` は `default` と `accept-edits` のみ許可。ワークスペース外のファイルアクセスはagyの権限判定で拒否されるが、OSの一時ディレクトリ(`%TEMP%` 等)はagy側の扱いにより対象外。

## 画像アセットの生成・編集

Antigravity CLIは画像生成を内包しており、このスキルのフロー(仕様書 → wrapper → 検収)のまま画像アセットの生成・編集を委任できる。画像タスクの仕様書を書く前に、このスキル同梱の `references/image-generation.md`(この `SKILL.md` と同じディレクトリの `references/` 配下)を読むこと。要点: headless では agent のシェルコマンドが権限拒否され(1.2.7 は sandbox 下、1.5.21 は Agent Mode accept-edits で実測)、生成物を指定パスへ複製・変換させると拒否で失敗する(1.2.7 で実測。1.5.21 ではコマンドの拒否を確認済みで、複製・変換そのものは再試行していない)。仕様書では「複製・変換・コマンド実行をしない」「`ARTIFACT_PATH:` に生成物の絶対パスを報告する」と指示する(1.2.7 と 1.5.21 で各 1 件確認)。1.2.16 以降、画像生成は組み込みの `image-generator` サブエージェントに委譲されるが、保存先は親会話の `brain/<conversation-id>/` 直下のままで、次の取り込み手順はそのまま使える(1.5.21 で生成・編集を各 1 件確認)。helper の自動検収は生成物を見ないので、helper 終了後に host が同梱の `<解決したscripts>/antigravity-artifact.ps1 import -Repo <repo> -ConversationId <wrapper が stderr に出す conversation_id> -Source <ARTIFACT_PATH> -Destination <repo 内パス>`(bash は `--repo/--conversation-id/--source/--destination`)で取り込む。helper が実体パス(`brain/<conversation-id>/` 直下、別会話・link 拒否)・magic bytes・寸法・拡張子一致・保護対象・上書き(`-Overwrite` 必須)を検査し SHA-256 付きで `[ANTIGRAVITY_ARTIFACT_OK]` を出す。destination の拡張子は `ARTIFACT_PATH` の実体(通常 `.jpg`)に合わせ、親ディレクトリは事前に作る。PNG が必要なら取り込み後に host が変換し、目視は省かない。仕様書にはアスペクト比(`1:1` 既定、`16:9`/`9:16`/`4:3`/`3:4`/`3:2`/`2:3`)を書き、UI アセットは「デバイスフレームを含めず UI 画面のみ」を明記する。編集はリファレンス画像の絶対パス(最大 3 枚は 1.2.7 のツール定義で、サブエージェント経由で同じかは未検証。パス直書きは 1.1.1 と 1.5.21 で実測。リファレンス画像は対象リポジトリの中に置く。accept-edits ではワークスペース外の読み取りが拒否されるため、外にある画像は先にリポジトリへ取り込む)を書き、変更点の限定列挙 + 維持項目の明示列挙で指示する。生成モデル名は応答に出ないため報告させない・推測で書かない。検収ではmagic bytes・バイト数・目視を省かない。
