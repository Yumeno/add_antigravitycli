# 作業記録 2026-12-02 — wrapper で Agent Mode を固定する

## 目的

Issue [#26](https://github.com/Yumeno/add_antigravitycli/issues/26) の対応。agy 1.5.7 で、保存済みのモードがないセッション(headless を含む)の既定 Agent Mode が Auto に変わった。wrapper は `--mode` / `--settings` を指定していなかったため、ユーザー環境の設定や agy の既定値によって権限の挙動が変わっていた。wrapper 側で用途ごとにモードを明示的に固定する。

## 体制

- 調査・実機検証・設計・work-log: Opus 5.5(メインループ)
- 実装(wrapper 両版、implement 両版、fake agy、テスト、README / SKILL.md): Sonnet サブエージェント

## 一次情報

### changelog(`agy changelog`、1.5.21 時点)

- 1.5.7: 既定 `Agent Mode` が Default から Auto に変更(headless `-p` を含む)。以前の挙動に戻すには `"agentMode": ""`
- 1.5.14 / 1.5.16: Auto モードのワークスペース外の読み取り・追記・VCS 管理下ファイルの編集を承認不要に変更
- 1.1.12: headless で `--mode` が有効になった
- 1.4.4: Windows 11 24H2 以降で Auto モードを提供

### 実機検証(agy 1.5.21、Windows 11 build 26300、headless + `--sandbox` + `--disable-slash-commands` + `--new-project`)

canary ファイルを置き、ファイルツール(`read_file` / `write_file`)による読み書きの結果を `stream-json` の step と `denied_actions` で確認した。各セル 1 回の試行。

| モード | ws 内 読み | ws 内 書き | ws 外 読み | ws 外 書き |
|---|---|---|---|---|
| 指定なし(= Auto) | — | — | 許可 | 許可(新規作成) |
| Default(`--settings` で `{"agentMode":""}`) | 許可 | 拒否 | 拒否 | 拒否 |
| accept-edits(`--mode accept-edits`) | — | 許可 | 拒否 | 拒否 |
| plan(`--mode plan`) | `--disable-slash-commands` と併用すると無効(`warning: --mode plan has no effect while slash command expansion is disabled.`) | | | |

- 「ws 外」はデスクトップ配下の通常ディレクトリで検証した。**OS の一時ディレクトリ(`%TEMP%`)配下は Default モードでも読み書きが許可された**(ワークスペースをデスクトップに置いた場合も同じ)。これは agy 側の扱いで、wrapper からは変えられない
- `trustedWorkspaces` は ws 外アクセスの判定に影響しなかった(`--settings` で空配列にしても結果は同じ)
- `--settings` はインライン JSON でもファイルパスでも効いた(Default でファイルパスを渡した場合も、ws 外の読み取りは拒否)
- 拒否時、headless は `jetski: ... headless mode cannot prompt for, so it was auto-denied` を stderr に出し、`denied_actions` に記録する(既存の wrapper の拒否検知でそのまま可視化される)
- `--mode` に Default を指定する値はない(`accept-edits` / `auto` / `plan` のみ)。そのため Default は `--settings` で指定する

## 設計

- wrapper に `-AgentMode` / `--agent-mode` を追加する。値は `default`(既定)/ `accept-edits` の 2 つだけ
  - `default`: 読み取り専用。`ask-antigravity` / `ask-antigravity-with-context` 用。ws 内の書き込みも拒否されるので、質問用途の安全側の既定値とする
  - `accept-edits`: `antigravity-implement` 用。ws(= 対象リポジトリ)内の編集を許可し、ws 外は拒否する
  - `auto` と `plan` は受け付けない(auto は ws 外アクセスを許可するため。plan は上記のとおり効かないため)
- `default` の `--settings` は、インライン JSON ではなく wrapper が所有する一時ファイル(作業ディレクトリの外)で渡す。PowerShell 版の `.cmd` / `.bat` 経由の起動は `"` を含む引数を安全チェックで拒否するため
- `%TEMP%` の例外は README に既知の制約として記載する

## implement のシェルコマンドについて(ユーザー判断)

実測では、Auto だと sandbox 内のシェルコマンド(`git --version`)が実行でき、accept-edits では拒否された(`denied_actions=[command (Bash)]`)。implement の仕様(`antigravity-implement-safety.txt`)は「コマンドは実行できない前提で静的に確認する」なので、accept-edits は仕様どおりの動作になる。ユーザー判断により accept-edits を採用した。コマンド実行は #17(host 駆動ループ)の範囲で扱う。

ほかに確認したこと:
- Web 検索(`search_web`)は Default でも許可された
- URL 取得のツールは Auto / Default どちらのセッションにもない(モードによる差ではない)

## 変更内容

- `scripts/antigravity-wrapper.{ps1,sh}`: `-AgentMode` / `--agent-mode`(`default` / `accept-edits`、大文字小文字は厳密一致)を追加
  - `default` は `%TEMP%`(sh は `${TMPDIR:-/tmp}`)に一時 settings ファイルを作って `--settings` で渡し、正常・失敗・タイムアウトのどの経路でも削除する
  - stderr の情報行に `agent_mode=` を追加
- `scripts/antigravity-implement.{ps1,sh}`: wrapper に `accept-edits` を指定
- `scripts/tests/fake-agy.{ps1,sh}`: 受け取った `--settings` ファイルのコピー機能を追加
- `scripts/tests/test-wrapper.{ps1,sh}`、`test-implement.{ps1,sh}`: 既定経路、accept-edits、不正値、一時ファイルの後始末、agy を起動しない経路のテストを追加
- README(安全設計、前提バージョン)と ask / implement の SKILL.md(両コピー)
- 同梱 bundle を sync tool で再配布

## 実機 E2E(agy 1.5.21、引数・環境変数で強制しない既定経路)

| 経路 | 結果 |
|---|---|
| ps1 wrapper、単純な質問 | 回答あり。`agent_mode=default` |
| ps1 wrapper、ws 外の canary を読ませる | `read_file` が拒否され、`[ANTIGRAVITY_DENIED_ACTIONS] read_file (ReadFile)` で exit 1。canary は出力されない |
| sh wrapper、同上 | 同じ結果(MSYS のパス変換で `--settings /tmp/...` が agy.exe に正しく届く)。一時 settings ファイルは残らない |
| ps1 wrapper、画像添付 | `read_file` 成功、回答 `Red` |
| ps1 implement(使い捨て Git repo) | `edit_file` 成功、`[ANTIGRAVITY_VERIFY_OK]` |
| sh implement(同) | `edit_file` 成功、rc=0、差分あり |

テスト(Sonnet 報告、fake agy): test-wrapper ps1 42/42・sh 42/42 を含め全スイート PASS。レビュー反映後にメインループで test-wrapper を再実行し、ps1 / sh とも 42/42。

## レビュー Round 1 と反映

- Codex gpt-5.6-terra(コード)
  - Major「最低バージョンが推奨止まり」→ 採用。README で 1.5.8 以降を必須と明記
    - 実行時のバージョン検査は入れない。`--mode` を無視する旧版(1.1.9〜1.1.11)は Auto 導入前なので Default になり、headless の書き込みは拒否される。`--settings` 未対応の版は起動時エラーになる。どちらも黙って危険側に倒れることはない
  - Major「`.cmd` 経由で、TEMP に cmd.exe の特殊文字を含むと失敗する」→ 不採用。wrapper 所有の作業ディレクトリももともと `%TEMP%` に作られ、同じ安全文字チェックを通る。今回の変更による退行ではない
  - Minor「settings ファイルを作る処理が try の外」→ 採用。書き込み失敗を `Fail`(後始末つき)へ回す
  - Minor「削除失敗を黙殺している」→ 不採用。残る中身は `{"agentMode":""}` だけで秘密情報はなく、既存の一時ディレクトリの後始末と同じ扱い
- agy(仕様)
  - Critical「ユーザーの settings.json に `agentMode` が明示されている場合、`--settings` / `--mode` が優先されるか未検証」→ ユーザーの許可を得て実測した。ユーザーの settings.json をバックアップして `"agentMode": "auto"` を一時的に追記し、ws 外の読み取りを試した。指定なしでは許可、`--settings <Default のファイル>` と `--mode accept-edits` ではどちらも拒否された。**ユーザー設定より wrapper の指定が優先される**。検証後に settings.json をバックアップから戻し、SHA-256 が元と一致することを確認した [実測: 1.5.21、各 1 件]。`--settings` がユーザー設定と項目単位でマージされるのか、丸ごと置き換えるのかは未検証
  - Major「Tool Permission `strict` との相互作用」→ changelog(1.5.7)によれば `strict` は accept-edits より優先され、編集にも承認を求める。その場合 implement は headless で拒否され、`denied_actions` で可視化される(安全側に失敗する)。ユーザーが自分で選んだ制限なので、wrapper では上書きしない
  - Major「README の前提バージョン」→ Codex と同じ指摘。採用済み
  - プロジェクト設定による上書き → 権限ルールは agy のプロジェクトに付くもので、wrapper は毎回 `--new-project` を付けるため引き継がれないと推定(未実測)
